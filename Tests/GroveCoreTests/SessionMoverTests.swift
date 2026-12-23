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
    /// from, and a session that writes its record before it has looked for its conversation. With
    /// `loses-keys` it throws away what is typed before it has, as Claude Code does.
    static let standIn = ##"""
    #!/usr/bin/perl
    use strict; use Time::HiRes qw(sleep time); $| = 1;
    my $dir = $ENV{CLAUDE_CONFIG_DIR}; my %is = map { $_ => 1 } @ARGV;
    sub after { my ($flag) = @_; for my $i (0..$#ARGV) { return $ARGV[$i + 1] if $ARGV[$i] eq $flag } }
    sub slurp { open(my $f, "<", shift) or return; local $/; <$f> }
    sub spill { my ($path, $text) = @_; open(my $f, ">", "$path.tmp"); print $f $text; close $f; rename "$path.tmp", $path }
    sub note { open(my $f, ">>", "$dir/../log"); print $f join(" ", @_), "\n"; close $f }
    if ($is{auth}) { sleep 0.02 while -e "$dir/slow-to-answer"; print -e "$dir/signed-out" ? "{\"loggedIn\": false}" : "{\"loggedIn\": true}"; exit }
    my $cwd = $ENV{PWD}; { require Cwd; $cwd = Cwd::getcwd() } $cwd .= "/.claude/worktrees/" . after("--worktree") if $is{"--worktree"}; (my $name = $cwd) =~ s/[^A-Za-z0-9]/-/g;
    if ($is{"-p"}) {
        my $text = slurp(after("--resume")) // do { print STDERR "No conversation found\n"; exit 1 };
        exit 0 if $is{"--no-session-persistence"};
        if (-e "$dir/no-copy") { print STDERR "Warning: something else\nDisk is full\n"; exit 1 }
        exit 0 if -e "$dir/says-it-copied";
        if (-e "$dir/slow-copy") { note("copying"); sleep 0.02 while -e "$dir/slow-copy" }
        my $id = after("--session-id"); (my $old = after("--resume")) =~ s/.*\/|\.jsonl$//g;
        my $from = "{\"type\":\"derived-from\",\"v\":1,\"sessionId\":\"$id\",\"sessions\":[{\"id\":\"$old\",\"via\":\"fork\"}]}\n";
        $from .= "{\"type\":\"mode\",\"remoteSourced\":true}\n" if -e "$dir/from-outside";
        spill("$dir/projects/$name/$id.jsonl", "$from$text");
        spill("$dir/copied-with", ($ENV{CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING} // "") . (slurp("$dir/file-history/$old/v1") // ""));
        if (opendir(my $h, "$dir/file-history/$old")) { mkdir "$dir/file-history/$id"; for (grep { !/^\./ } readdir $h) { spill("$dir/file-history/$id/$_", slurp("$dir/file-history/$old/$_")) } }
        note(after("--resume") =~ /^\Q$dir\E\/projects\/\Q$name\E\// ? "copy" : "copy-from-outside", $id); exit 0;
    }
    my $id = after("--resume"); my $record = "$dir/sessions/$$.json"; my $at = int(time * 1000);
    sub record { spill($record, "{\"pid\":$$,\"sessionId\":\"$id\",\"cwd\":\"$cwd\",\"kind\":\"interactive\",\"startedAt\":$at" . ($_[0] ? ",\"status\":\"$_[0]\"" : "") . "}") }
    $SIG{TERM} = sub {
        unlink $record; sleep 0.05; note("end", $id);
        if (my $words = slurp("$dir/last-words")) { open(my $f, ">>", "$dir/projects/$name/$id.jsonl"); print $f $words; close $f }
        exit 143;
    };
    note("start", $id); spill("$dir/started-with", $ENV{CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING} // "nothing");
    note("list", $ENV{CLAUDE_CODE_TASK_LIST_ID}) if $ENV{CLAUDE_CODE_TASK_LIST_ID};
    if (-e "$dir/asks") { print "Do you trust this folder?\n"; my $yes = <STDIN> =~ /yes/; unlink "$dir/asks"; if (!$yes) { note("end", $id); exit 1 } }
    record(); sleep 0.15;
    if (-e "$dir/broken" or !-e "$dir/projects/$name/$id.jsonl") { unlink $record; print "No conversation found\n"; note("end", $id); exit 1 }
    my ($account) = $dir =~ /([^\/]+)$/;
    if (-e "$dir/loses-keys") { require POSIX; POSIX::tcflush(0, POSIX::TCIFLUSH()) }
    print "on a key\n" if $ENV{ANTHROPIC_API_KEY};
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
        let screen: String?
        func screen(of place: TerminalPlace) async -> String? { screen }
        func canReach(_ place: TerminalPlace) async -> Bool { place.tty == terminal.tty }
        func type(_ line: String, in place: TerminalPlace) async throws { terminal.send("\u{15}\(line)\r") }
        func openTab(running line: String, title: String, cwd: String, app: TerminalPlace.App?) async throws {
            throw GroveError.io("no tabs here")
        }
    }

    /// `screen`: what the terminal shows, where that can be read.
    private func mover(_ terminal: PtySession, shell: Bool = false, screen: String? = nil) throws -> SessionMover {
        let shellIdentity = shell || screen != nil ? try XCTUnwrap(ProcessIdentity(pid: terminal.pid)) : nil
        let tty = terminal.tty
        var setup = SessionMover.Setup(folders: folders, store: store, claude: claude.path, tool: try browTool(), home: root.path,
                                       terminals: Typing(terminal: terminal, screen: screen))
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
        XCTAssertLessThan(try XCTUnwrap(journal.gap), 20)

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

    /// The first things the copy asks Brow for are its questions and its queue: by then they are its own.
    func testTheConversationIsTheCopysBeforeItStarts() async throws {
        let queue = AccountQueue([first.configDir, second.configDir])
        try queues.set(queue, for: session)
        let mover = try mover(start()), seen = Seen()
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let (store, queues, session) = (store!, queues, session)
        let journal = try await mover.move(plan) { step in
            guard step == .starting, let now = try? store.currentSession(of: session) else { return }
            seen.add(step, queues.queue(for: now) == queue ? now : "no queue")
        }
        XCTAssertEqual(seen.all.map(\.1), [journal.newSession])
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

    /// The copy has the goal too, and Claude Code takes it up again only when it is told.
    func testAGoalIsNamedInWhatTheCopyHearsFirst() async throws {
        try mark("status", first, "busy")
        let terminal = try start()
        try add([#"{"type":"attachment","timestamp":"\#(now)","attachment":{"type":"goal_status","met":false,"condition":"all is painted"}}"#],
                to: session, first)
        _ = try await move(mover(terminal))
        terminal.wait(for: #"The goal set for this session still stands: "all is painted"."#)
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

    /// Seen with real sessions: told to call `wait` again by us and not to call it by Claude Code, which
    /// had found the note of the old one, a copy did nothing, and its limit began anew without it.
    func testTheNoteOfAWaitThatIsGoneStaysBehind() async throws {
        let terminal = try start()
        _ = try current()
        try add([#"{"type":"assistant","timestamp":"\#(now)","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"mcp__plugin_brow_brow__wait","input":{"until":"reset"}}]}}"#,
                 #"{"type":"user","timestamp":"\#(now)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Started server-side task w1. It keeps running on the server."}]}}"#],
                to: session, first)
        let notes = "\(project(first))/\(session)/mcp-tasks"
        try FileManager.default.createDirectory(atPath: notes, withIntermediateDirectories: true)
        try write(["taskId": "w1", "serverName": "plugin:brow:brow"], to: notes + "/mcp-task-w1.meta.json")
        try write(["taskId": "d1", "serverName": "deployer"], to: notes + "/mcp-task-d1.meta.json")
        let journal = try await move(mover(terminal))
        terminal.wait(for: "call `limits` first, and `wait` again")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: "\(project(second))/\(journal.newSession)/mcp-tasks"), ["mcp-task-d1.meta.json"],
                       "another server's task may go on")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: notes).count, 2, "the original loses nothing")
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

    /// Its user has said yes to the folder in this conversation; the other account need not know it.
    func testFoldersAddedOnTheWayGoAlong() async throws {
        let (notes, gulls) = (root.appendingPathComponent("field-notes").path, root.appendingPathComponent("gulls").path)
        for folder in [notes, gulls] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try write(["hasCompletedOnboarding": true, "projects": [work: ["hasTrustDialogAccepted": true], notes: ["hasTrustDialogAccepted": true]]],
                  to: second.configDir + "/.claude.json")
        try add(#"{"type":"attachment","attachment":{"type":"environment","snapshot":{"additionalWorkingDirectories":["\#(notes)","\#(gulls)"]}}}"#)
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        XCTAssertFalse(plan.losses.contains { $0.contains("gulls") })
        let journal = try await mover.move(plan)
        XCTAssertNil(journal.notes)
        XCTAssertTrue(try arguments(second).contains(#"{"permissions":{"additionalDirectories":["\#(notes)","\#(gulls)"]}}"#))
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

    /// A list the user has named is the same one in every account: only what was added goes again.
    func testAFailedMoveTakesItsTasksOutOfANamedList() async throws {
        let fm = FileManager.default
        for (account, task) in [(first, "1"), (second, "2")] {
            try fm.createDirectory(atPath: "\(account.configDir)/tasks/harbor", withIntermediateDirectories: true)
            try Data(account.name.utf8).write(to: URL(fileURLWithPath: "\(account.configDir)/tasks/harbor/\(task).json"))
        }
        try mark("broken", second)
        let terminal = try PtySession(browTool().path, ["run", "--", claude.path, "--resume", session],
                                      environment: environment.merging(["CLAUDE_CODE_TASK_LIST_ID": "harbor"]) { $1 }, cwd: work)
        terminal.wait(for: "open pear")
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: "\(second.configDir)/tasks/harbor"), ["2.json"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: "\(first.configDir)/tasks/harbor"), ["1.json"])
    }

    func testAFailedMoveLeavesNoTaskListBehind() async throws {
        let list = "\(first.configDir)/tasks/\(session)"
        try FileManager.default.createDirectory(atPath: list, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: list + "/1.json"))
        try mark("broken", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.configDir + "/tasks"))
    }

    func testAFolderIsToppedUpAndNothingInItReplaced() throws {
        let (mine, theirs) = (root.appendingPathComponent("mine"), root.appendingPathComponent("theirs"))
        for (folder, names) in [(mine, ["a", "b", "left"]), (theirs, ["b"])] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("deep"), withIntermediateDirectories: true)
            for name in names {
                for file in [name, "deep/" + name] { try Data(folder.lastPathComponent.utf8).write(to: folder.appendingPathComponent(file)) }
            }
        }
        var added: [MoveJournal.Added] = []
        XCTAssertEqual(SessionMover.fill(theirs.path, from: mine.path, but: ["left"], &added), 0)
        XCTAssertEqual(Set(added.map(\.path)), Set(["a", "deep/a", "deep/left"].map { theirs.path + "/" + $0 }), "what was there is not its own")
        func text(_ name: String) -> String? { try? String(contentsOf: theirs.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertEqual(["a", "b", "left", "deep/a", "deep/b", "deep/left"].map(text), ["mine", "theirs", nil, "mine", "theirs", "mine"])
        XCTAssertEqual(SessionMover.fill(theirs.path, from: "/nowhere", &added), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: theirs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: theirs.path) }
        try Data("new".utf8).write(to: mine.appendingPathComponent("c"))
        XCTAssertEqual(SessionMover.fill(theirs.path, from: mine.path, but: ["left"], &added), 1, "counted, and said")
    }

    /// Among thousands of long outputs one may be unreadable. The others go along, and it is one
    /// that did not, not a whole folder.
    func testOneFileThatCannotBeReadIsOne() throws {
        let (mine, theirs) = (root.appendingPathComponent("mine/deep"), root.appendingPathComponent("theirs"))
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] { try Data("x".utf8).write(to: mine.appendingPathComponent(name)) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mine.path + "/b")
        var added: [MoveJournal.Added] = []
        XCTAssertEqual(SessionMover.fill(theirs.path, from: root.path + "/mine", &added), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: theirs.path + "/deep").sorted(), ["a", "c"])
    }

    // MARK: - What the end cuts off

    private func add(_ lines: [String], to id: String, _ account: AccountConfig) throws {
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: transcript(id, account)))
        try file.seekToEnd()
        try file.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try file.close()
    }
    private var now: String { Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    /// It waited in the session's queue, and was nowhere to be found after the move.
    func testWhatTheUserHadTypedAheadGoesAlongWhole() async throws {
        let terminal = try start()
        _ = try current()
        try add([#"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(now)","content":"Now the mast.\nIn green."}"#,
                 #"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(now)","content":"/deploy harbor"}"#], to: session, first)
        let journal = try await move(mover(terminal))
        XCTAssertTrue(journal.wasWorking)
        terminal.wait(for: "you have not seen it yet. Do it as well:")
        terminal.wait(for: "Now the mast.\r\nIn green.")
        XCTAssertEqual(journal.notes, ["/deploy, which you had typed ahead, did not run. Type it again."])
        let text = try String(contentsOf: journalFile(journal), encoding: .utf8)
        XCTAssertFalse(text.contains("mast"), "the journal holds no words of the user's")
    }

    /// Claude Code itself says which commands its end has stopped, also one it had put in the
    /// background by itself. Nobody looked for that one, and the session stayed silent.
    func testACommandClaudeCodeMovedToTheBackgroundIsNamed() async throws {
        let terminal = try start()
        _ = try current()
        try add([#"{"type":"assistant","timestamp":"\#(now)","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make boats"}}]}}"#,
                 #"{"type":"user","timestamp":"\#(now)","toolUseResult":{"backgroundTaskId":"b1"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Command was moved to the background (ID: b1)"}]}}"#],
                to: session, first)
        let notice = #"<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>t1</tool-use-id>\n<status>killed</status>\n</task-notification>"#
        try mark("last-words", first, #"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(Date().addingTimeInterval(60).formatted(.iso8601))","content":"\#(notice)"}"# + "\n")
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .moved)
        terminal.wait(for: "monitors that were stopped: `make boats`.")
    }

    func testThePointsToGoBackToAreLentForTheCopyAlone() async throws {
        let mine = "\(first.configDir)/file-history/\(session)"
        try FileManager.default.createDirectory(atPath: mine, withIntermediateDirectories: true)
        try Data("-old".utf8).write(to: URL(fileURLWithPath: mine + "/v1"))
        let terminal = try start()
        _ = try await move(mover(terminal))
        func read(_ name: String) throws -> String { try String(contentsOfFile: second.configDir + "/" + name, encoding: .utf8) }
        XCTAssertEqual(try read("copied-with"), "1-old", "the variable, and the old versions of the files")
        XCTAssertEqual(try read("started-with"), "nothing", "it is not the session's")
        XCTAssertNil(FileStat("\(second.configDir)/file-history/\(session)"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mine + "/v1"))
    }

    /// Between two disks there is no second name for a file.
    func testACopyThatWasLentIsKnownAsOneAndNothingElseIsTakenAway() throws {
        let terminal = try start()
        let mover = try mover(terminal)
        var journal = try leave(.ended, old: nobody, run: "ab12", copy: copyID)
        let own = transcript(session, second)
        journal.lent = own
        mover.lendCopy(journal, as: own)
        XCTAssertEqual(try String(contentsOfFile: own, encoding: .utf8), try String(contentsOfFile: transcript(session, first), encoding: .utf8))
        XCTAssertEqual(mover.lend(journal), own)
        mover.takeBack(&journal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: own))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project(second)), [])

        // Brow went away before it had its name.
        journal.lent = own
        try Data("half".utf8).write(to: URL(fileURLWithPath: project(second) + "/.\(journal.id).lent"))
        mover.takeBack(&journal)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project(second)), [])

        try Data("another".utf8).write(to: URL(fileURLWithPath: own))
        journal.lent = own
        XCTAssertNil(mover.lend(journal))
        mover.takeBack(&journal)
        XCTAssertEqual(try String(contentsOfFile: own, encoding: .utf8), "another")
    }

    /// Such a copy looks whole, and has no job, no goal and no point to go back to.
    func testACopyThatLeftThingsOutIsNotPassedOverInSilence() async throws {
        try mark("from-outside", second)
        let terminal = try start()
        _ = try current()
        try add([#"{"type":"attachment","timestamp":"\#(now)","attachment":{"type":"goal_status","met":false,"condition":"all is painted"}}"#,
                 #"{"type":"user","timestamp":"\#(now)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"Scheduled recurring job ab12cd34 (Every day)."}]}}"#],
                to: session, first)
        let journal = try await move(mover(terminal), continuing: .always)
        XCTAssertEqual(journal.notes, ["The scheduled jobs did not come along. Have Claude create them again.",
                                       "The goal did not come along. Set it again with /goal."])
        terminal.wait(for: "The session was moved to another account by Brow.")
        XCTAssertFalse(terminal.output.contains("still stands"))
        XCTAssertFalse(terminal.output.contains("still set"))
    }

    /// Before the session is ended, and after it runs again: what an update of Claude Code has changed.
    func testAClaudeCodeThatLosesTheGoalIsNamedBeforeAndInTheJournal() async throws {
        let version = root.appendingPathComponent("versions/2.1.360")
        let forgetful = Self.standIn.replacingOccurrences(of: #""$from$text""#, with: #"$from . join("", grep { !/goal_status/ } split(/^/, $text))"#)
        XCTAssertNotEqual(forgetful, Self.standIn)
        try PrivateFile.write(Data(forgetful.utf8), to: version, mode: 0o755)
        try FileManager.default.removeItem(at: claude)
        try FileManager.default.createSymbolicLink(at: claude, withDestinationURL: version)
        let terminal = try start()
        let mover = try mover(terminal)
        let alarm = "Claude Code 2.1.360 is new. Brow's test copy lost: the goal."
        let plan = try await mover.plan(try current(), to: second, accounts: [first, second])
        XCTAssertEqual(plan.losses.first, alarm)

        // This one has no goal to lose: it says nothing of that.
        try add([#"{"type":"tide-table","timestamp":"\#(now)"}"#], to: session, first)
        let journal = try await mover.move(plan)
        XCTAssertEqual(journal.claude, "2.1.360")
        XCTAssertEqual(journal.unknown, ["record tide-table": 1])
        XCTAssertEqual(journal.news, "Brow has no word yet for: record tide-table.")
        XCTAssertEqual(mover.journals.all().first, journal, "on file as well")
        XCTAssertEqual(mover.trial.known()?.lost, [.goal])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folders.rehearsal.path))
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

    /// It has all it had. What its end has cut off is another matter.
    func testASessionThatComesBackIsNotToldWhatTheCopyLacked() async throws {
        for mark in ["broken", "from-outside"] { try self.mark(mark, second) }
        let terminal = try start()
        _ = try current()
        try add([#"{"type":"attachment","timestamp":"\#(now)","attachment":{"type":"goal_status","met":false,"condition":"all is painted"}}"#,
                 #"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(now)","content":"/deploy harbor"}"#], to: session, first)
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(journal.notes, ["/deploy, which you had typed ahead, did not run. Type it again."])
    }

    func testWhenThereIsNoCopyTheSessionComesBack() async throws {
        try mark("no-copy", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(journal.problem, "Claude Code did not copy the conversation: Disk is full")
        XCTAssertEqual(running(first).map(\.sessionId), [session])
    }

    /// It stands on the session's card: no command line, and nothing only a program reads.
    func testWhatWentWrongIsSaidInWords() async throws {
        try mark("slow-copy", second)
        let late = try start()
        var mover = try mover(late)
        let ready = try await mover.plan(current(), to: second, accounts: [first, second])
        mover.patience.copy = 2
        let slow = try await mover.move(ready)
        XCTAssertEqual(slow.problem, "Claude Code did not copy the conversation: it took longer than 2 seconds")
        late.send("/exit\n")
        XCTAssertNotNil(late.waitForEnd())
        try FileManager.default.removeItem(atPath: second.configDir + "/slow-copy")

        let terminal = try start(), store = HarnessFolder(root: folders.root).database.path
        mover = try self.mover(terminal)
        mover.patience.login = 2
        try mark("slow-to-answer", second)
        do {
            _ = try await mover.plan(current(), to: second, accounts: [first, second])
            XCTFail("nobody knows whether it is signed in")
        } catch { XCTAssertEqual("\(error)", "Claude Code did not answer in 2 seconds. Try again.") }
        try FileManager.default.removeItem(atPath: second.configDir + "/slow-to-answer")
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let unwritten = try await mover.move(plan) { step in
            guard step == .copied else { return }
            let sqlite = Process()
            sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            sqlite.arguments = [store, "ALTER TABLE session RENAME TO gone"]
            try? sqlite.run()
            sqlite.waitUntilExit()
        }
        XCTAssertEqual(unwritten.step, .returned)
        XCTAssertEqual(unwritten.problem?.hasPrefix("Brow's store: "), true, unwritten.problem ?? "")
    }

    /// The account's other folder is signed in too, and has never heard of the conversation.
    func testASessionInAnAccountsSecondFolderComesBackThere() async throws {
        try mark("broken", second)
        let main = root.appendingPathComponent("pearmain").path
        try FileManager.default.createDirectory(atPath: main + "/sessions", withIntermediateDirectories: true)
        let account = AccountConfig(name: "Pear", configDir: main, aliasDirs: [first.configDir])
        let terminal = try start()
        let mover = try mover(terminal)
        let journal = try await mover.move(mover.plan(current(), to: second, accounts: [account, second]))
        XCTAssertEqual(journal.step, .returned)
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
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project(second)).filter { $0.hasSuffix(".jsonl") }, [], "the copy is nobody's")
    }

    /// The session had ended when the journal could not take the next entry: that was the end of
    /// the move as well, with nothing running.
    func testAJournalThatTakesNoMoreEntriesDoesNotLoseTheSession() async throws {
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let moves = folders.moves.path
        defer { chmod(moves, 0o700) }
        let journal = try await mover.move(plan) { step in if step == .ending { chmod(moves, 0o500) } }
        XCTAssertEqual(journal.step, .moved)
        XCTAssertEqual(running(second).map(\.sessionId), [journal.newSession])
        // Its last word is not on the disk. The next look finds out, though its mover still runs.
        chmod(moves, 0o700)
        let settled = await mover.recover()
        XCTAssertEqual(settled.map(\.step), [.moved])
        XCTAssertEqual(try store.currentSession(of: session), journal.newSession)
    }

    func testAMoveThatCannotEvenBeWrittenDownLeavesTheSessionAlone() async throws {
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let moves = folders.moves.path
        defer { chmod(moves, 0o700) }
        do {
            _ = try await mover.move(plan) { step in if step == .planned { chmod(moves, 0o500) } }
            XCTFail("it went on")
        } catch {}
        XCTAssertEqual(running(first).map(\.pid), [plan.session.pid])
        let run = try XCTUnwrap(plan.run)
        XCTAssertNil(SupervisorRuns(folders: folders).hold(run.id), "or it would come back when its user leaves it")
    }

    /// One session has started another, in a terminal of its own. Moved as the one the supervisor
    /// runs, the inner one never came back, and the outer was ended as its copy.
    func testASessionInsideAnotherIsNotTakenForIt() async throws {
        let terminal = try PtySession(browTool().path, ["run", "--", "/usr/bin/script", "-q", "/dev/null", claude.path, "--resume", session],
                                      environment: environment, cwd: work)
        terminal.wait(for: "open pear")
        let inner = try current()
        let runs = SupervisorRuns(folders: folders)
        let outer = try XCTUnwrap(runs.live().first?.child)
        XCTAssertNotEqual(outer.pid, inner.pid)
        XCTAssertNil(runs.supervising(inner.pid))
        XCTAssertNotNil(runs.supervising(outer.pid))
        let mover = try mover(terminal)
        let problem = await problem { _ = try await mover.plan(inner, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .cannotStay(.unknownTerminal(name: "Lantern")))
        XCTAssertTrue(outer.isRunning)
        XCTAssertEqual(running(first).map(\.pid), [inner.pid])
    }

    // MARK: - Refused while the session still runs

    /// Nobody misses it until the session is started again, and then it starts nowhere.
    func testASessionWhoseServersFileIsGoneIsNotEnded() async throws {
        let file = work + "/servers.json"
        try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        let terminal = try start(["--mcp-config", "./servers.json", "--settings", #"{"a":1}"#])
        let (mover, session) = (try mover(terminal), try current())
        try FileManager.default.removeItem(atPath: file)
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .fileGone("./servers.json"))
        XCTAssertEqual(problem?.description, "servers.json, which this session was started with, is gone. Without it the session cannot start again.")
        XCTAssertEqual(running(first).map(\.pid), [session.pid])

        try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        _ = try await move(mover)
        terminal.wait(for: "|--mcp-config|\(file)|--settings|{")
    }

    func testAnAccountWhoseFolderForTheProjectLeadsNowhereIsRefused() async throws {
        try FileManager.default.removeItem(atPath: project(second))
        try FileManager.default.createSymbolicLink(atPath: project(second), withDestinationPath: root.path + "/nowhere")
        let terminal = try start()
        let (mover, session) = (try mover(terminal), try current())
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .notReady("Plum", .brokenLink))
    }

    func testASessionThatWentToTheBackgroundIsLeftAlone() async throws {
        let terminal = try start()
        let (mover, session) = (try mover(terminal), try current())
        try FileManager.default.createDirectory(atPath: first.configDir + "/jobs/ab12", withIntermediateDirectories: true)
        try write(["sessionId": copyID, "movedFromSessionId": session.sessionId], to: first.configDir + "/jobs/ab12/state.json")
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .halfInBackground)
    }

    // MARK: - What is typed and not sent

    private func box(_ rows: String...) -> String {
        let border = String(repeating: "─", count: 100)
        return ([border] + rows + [border, "  ⏵⏵ auto mode on (shift+tab to cycle)"]).joined(separator: "\n")
    }

    /// Hits a key in the session, which is all the kernel tells of it.
    private func type(_ terminal: PtySession) {
        terminal.send("ahoy\n")
        terminal.wait(for: "heard ahoy")
    }

    /// Every file under Brow's folder: the draft is in none of them once it is typed.
    private func files() throws -> String {
        let names = try FileManager.default.subpathsOfDirectory(atPath: folders.root.path)
        return names.compactMap { FileManager.default.contents(atPath: folders.root.appendingPathComponent($0).path) }
            .map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    func testWhatIsTypedAndNotSentGoesAlong() async throws {
        try mark("loses-keys", second)
        let terminal = try start()
        type(terminal)
        let mover = try mover(terminal, screen: box("❯\u{A0}paint the stern", "", "  and the oars"))
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        XCTAssertEqual(plan.losses, [])
        let folder = folders.moves
        let seen = Seen()
        let journal = try await mover.move(plan) { step in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                seen.add(step, String(decoding: FileManager.default.contents(atPath: folder.appendingPathComponent(name).path) ?? Data(), as: UTF8.self))
            }
        }
        XCTAssertEqual(journal.step, .moved)
        // As a terminal pastes it, line by line, and the last one waits for its user.
        terminal.wait(for: "heard \u{1B}[200~paint the stern\u{1B}[201~\r\nheard \r\n")
        XCTAssertFalse(terminal.output.contains("and the oars"), "not sent")
        terminal.send("!\n")
        terminal.wait(for: "heard \u{1B}[200~and the oars\u{1B}[201~!")
        XCTAssertFalse(try arguments(second).joined().contains("stern"))
        XCTAssertFalse(seen.all.contains { $0.1.contains("stern") }, "nor in the journal")
        XCTAssertFalse(try files().contains("stern"), "nor anywhere else")
    }

    func testItComesBackWithASessionThatComesBack() async throws {
        try mark("broken", second)
        let terminal = try start()
        try mark("loses-keys", first)
        type(terminal)
        let journal = try await move(mover(terminal, screen: box("❯\u{A0}paint the stern", "  and the oars")))
        XCTAssertEqual(journal.step, .returned)
        terminal.wait(for: "heard \u{1B}[200~paint the stern\u{1B}[201~\r\n")
        terminal.send("!\n")
        terminal.wait(for: "heard \u{1B}[200~and the oars\u{1B}[201~!")
        XCTAssertFalse(try files().contains("stern"))
    }

    /// The mover died with the session ended: its supervisor has the draft, and starts it with it.
    func testItComesBackWhenBrowIsGone() async throws {
        let terminal = try start()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let runs = SupervisorRuns(folders: folders)
        let run = try XCTUnwrap(runs.supervising(old.pid))
        let journal = try leave(.ended, old: old, run: run.id, copy: copyID)
        let fallback = try SessionMover.prompted(XCTUnwrap(journal.original), nil, draft: "paint the stern\nand the oars")
        try runs.setHold(.init(mover: nobody, message: "Moving…", fallback: fallback), for: run.id)
        try mark("loses-keys", first)
        kill(old.pid, SIGTERM)
        eventually { !old.isRunning }
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.returned])
        terminal.wait(for: "heard \u{1B}[200~paint the stern\u{1B}[201~\r\n")
    }

    /// What stands in the box then is Claude Code's own.
    func testWithoutAKeyThereIsNothing() async throws {
        let terminal = try start()
        try add([#"{"type":"user","timestamp":"\#(now)","message":{"role":"user","content":"What next?"}}"#,
                 #"{"type":"assistant","timestamp":"\#(now)","message":{"role":"assistant","content":[{"type":"text","text":"The stern."}]}}"#], to: session, first)
        let mover = try mover(terminal, screen: box("❯\u{A0}yes, paint it"))
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        XCTAssertEqual(plan.losses, [])
        _ = try await mover.move(plan)
        // As long as one would take to be typed.
        try await Task.sleep(nanoseconds: 300_000_000)
        terminal.send("ahoy\n")
        terminal.wait(for: "heard ahoy")
        XCTAssertFalse(terminal.output.contains("paint it"))
    }

    func testADraftNobodyCanReadIsSaidToBeLost() async throws {
        let terminal = try start()
        type(terminal)
        let lost = ["Anything typed and not sent is lost. Send it or copy it first."]
        for screen in [box("❯\u{A0}[Pasted text #1 +29 lines]"), "", nil] {
            let plan = try await mover(terminal, screen: screen).plan(current(), to: second, accounts: [first, second])
            XCTAssertEqual(plan.losses, lost, screen ?? "no screen")
        }
        // For the question before the move, which nobody wants to wait for.
        try mark("signed-out", second)
        let losses = await (try mover(terminal)).losses(try current(), to: second, accounts: [first, second])
        XCTAssertEqual(losses, lost, "Claude Code is not asked")
    }

    func testAKeyAfterTheLastPromptMayBeADraft() async throws {
        let terminal = try start()
        let session = try current()
        let path = transcript(self.session, first)
        type(terminal)
        XCTAssertLessThan(try XCTUnwrap(SessionMover.lastKey(of: session.pid)).distance(to: Date()), 5)
        XCTAssertTrue(SessionMover.mayHaveDraft(session.pid, transcript: path))
        try add([#"{"type":"user","timestamp":"\#(now)","message":{"role":"user","content":"ahoy"}}"#], to: self.session, first)
        XCTAssertFalse(SessionMover.mayHaveDraft(session.pid, transcript: path), "that was the prompt")
    }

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

    /// Its process still runs, and may be this one. Only the lock says that somebody is at it.
    func testAMoveIsLeftToWhoeverHoldsItsLockAndToNobodyElse() async throws {
        let terminal = try start()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let left = try leave(.planned, old: old, run: "ab12", copy: copyID)
        let journals = MoveJournals(folders: folders)
        var lock = try journals.lock(session)
        // A week in, the file of a lock looks old, and is held all the same.
        let file = folders.moves.appendingPathComponent(session + ".lock").path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 24 * 3600)], ofItemAtPath: file)
        let held = await (try mover(terminal)).recover()
        XCTAssertEqual(held, [])
        XCTAssertNil(try journals.lock(session), "nobody else gets it")
        XCTAssertEqual(journals.latest(left)?.step, .planned)
        withExtendedLifetime(lock) {}
        lock = nil
        _ = journals.all()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file), "nobody holds it now")
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.kept])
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

    /// Brow had not ended it yet: its user has closed it, and wants no session in that shell.
    func testASessionItsUserHadLeftIsNotOpenedAgain() async throws {
        let terminal = try startInShell()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let place = TerminalPlace(tty: terminal.tty, app: .cmux, shell: try XCTUnwrap(ProcessIdentity(pid: terminal.pid)))
        _ = try leave(.planned, old: old, run: "ab12", place: place, copy: copyID)
        kill(old.pid, SIGTERM)
        eventually { !old.isRunning && place.isAtPrompt }
        terminal.forget()
        let settled = await (try mover(terminal, shell: true)).recover()
        XCTAssertEqual(settled.map(\.step), [.kept])
        XCTAssertFalse(terminal.output.contains("run ab12"))
        XCTAssertEqual(running(first).map(\.sessionId), [])
    }

    /// Its user has read why: nothing is left to settle, and to say in other words.
    func testAMoveThatCouldNotBeginIsOver() async throws {
        let terminal = try startInShell(), mover = try mover(terminal, shell: true), runs = folders.runs
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        try PrivateFile.makeFolder(runs)
        defer { chmod(runs.path, 0o700) }
        do {
            _ = try await mover.move(plan) { if $0 == .planned { chmod(runs.path, 0o500) } }
            XCTFail("the supervisor cannot be told")
        } catch {}
        chmod(runs.path, 0o700)
        XCTAssertEqual(mover.journals.all().map(\.step), [.kept])
        XCTAssertEqual(mover.journals.all().first?.problem?.contains("cannot write"), true)
        XCTAssertEqual(running(first).map(\.sessionId), [session])
        let settled = await mover.recover()
        XCTAssertEqual(settled.map(\.step), [])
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
