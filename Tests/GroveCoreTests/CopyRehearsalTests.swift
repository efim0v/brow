// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

/// What Brow finds out about a Claude Code it has not seen before, with stand-ins that copy a
/// conversation well or badly.
final class CopyRehearsalTests: XCTestCase {
    private var root: URL!
    private var folders: SessionFolders { SessionFolders(root: root.appendingPathComponent("state")) }

    override func setUpWithError() throws { root = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("rehearsal").path)) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private enum Manner: String { case whole, goalless, foreign, failing, hanging }

    /// A `claude` that copies as Claude Code does, but for what its manner leaves out. It says in a
    /// file each time it is run, with its pid.
    @discardableResult
    private func install(_ version: String, _ manner: Manner) throws -> String {
        let program = root.appendingPathComponent("versions/" + version), link = root.appendingPathComponent("claude")
        try PrivateFile.write(Data("""
        #!/usr/bin/perl
        use strict; my ($manner, $log) = ("\(manner.rawValue)", "\(root.path)/runs");
        open(my $l, ">>", $log); print $l "$$ $ENV{CLAUDE_CONFIG_DIR} $ENV{HTTPS_PROXY}\\n"; close $l;
        if ($manner eq "failing") { print STDERR "It rains\\n"; exit 1 }
        sleep 60 if $manner eq "hanging";
        sub after { my ($flag) = @_; for my $i (0..$#ARGV) { return $ARGV[$i + 1] if $ARGV[$i] eq $flag } }
        my ($from, $id, $dir) = (after("--resume"), after("--session-id"), $ENV{CLAUDE_CONFIG_DIR});
        (my $to = $from) =~ s/([^\\/]+)\\.jsonl$/$id.jsonl/; my $old = $1;
        open(my $in, "<", $from) or exit 1; open(my $out, ">", $to);
        while (<$in>) {
            next if $manner eq "goalless" and /"goal_status"/;
            s/^\\{/{"remoteSourced":true,/ if $manner eq "foreign";
            print $out $_;
        }
        mkdir "$dir/file-history/$id"; system("/bin/cp", "-R", "$dir/file-history/$old/", "$dir/file-history/$id");
        """.utf8), to: program, mode: 0o755)
        unlink(link.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        return link.path
    }

    private var rehearsal: CopyRehearsal { CopyRehearsal(folders: folders, claude: root.path + "/claude") }
    private var runs: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("runs"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    private var isLeftBehind: Bool { FileStat(folders.rehearsal.path) != nil }

    func testTheMadeUpConversationHasEverythingOneCanLose() throws {
        let made = try MadeUpConversation(in: root.path + "/one", cwd: root.path, version: "2.1.357")
        let itself = CopiedConversation.compare(original: made.transcript, copy: made.transcript)
        XCTAssertEqual(itself.kept, Set(ConversationPart.allCases))
        XCTAssertEqual(KnownRecords.unknown(in: made.transcript), [:])
        XCTAssertEqual(TranscriptState.read(path: made.transcript).title, MadeUpConversation.title)
    }

    func testAWholeCopyIsNothingToSpeakOfAndIsMadeOnce() async throws {
        try install("2.1.360", .whole)
        XCTAssertNil(rehearsal.known())
        let outcome = await rehearsal.outcome()
        XCTAssertEqual(outcome?.lost, [])
        XCTAssertEqual(outcome?.version, "2.1.360")
        XCTAssertFalse(isLeftBehind)
        let (alarm, allows) = (await rehearsal.alarm(), await rehearsal.allowsMovesByThemselves())
        XCTAssertNil(alarm)
        XCTAssertTrue(allows)
        XCTAssertEqual(runs.count, 1, "never twice for one version")
        XCTAssertTrue(runs[0].contains(folders.rehearsal.path), "in an account of Brow's own")
    }

    func testALostGoalIsSaid() async throws {
        try install("2.1.360", .goalless)
        let alarm = await rehearsal.alarm()
        XCTAssertEqual(alarm, "Claude Code 2.1.360 is new. Brow's test copy lost: the goal.")
        let allows = await rehearsal.allowsMovesByThemselves()
        XCTAssertFalse(allows)
        XCTAssertEqual(runs.count, 1)
        XCTAssertFalse(isLeftBehind)
        // Only who asks for it has it tried again.
        let again = await rehearsal.again()
        XCTAssertEqual(again?.lost, [.goal])
        XCTAssertEqual(runs.count, 2)
    }

    func testACopyMarkedAsForeignHasNoGoalAndNoJobs() async throws {
        try install("2.1.360", .foreign)
        let outcome = await rehearsal.outcome()
        XCTAssertEqual(outcome?.loss, "the goal, the scheduled jobs")
        XCTAssertFalse(isLeftBehind)
    }

    func testNoCopyAtAll() async throws {
        try install("2.1.360", .failing)
        let outcome = await rehearsal.outcome(), second = await rehearsal.outcome()
        XCTAssertEqual(outcome?.lost, [.conversation])
        XCTAssertEqual(outcome?.alarm, "Claude Code 2.1.360 is new, and Brow could not try it out.")
        XCTAssertEqual(second, outcome)
        XCTAssertEqual(runs.count, 1, "a failure is a result")
        XCTAssertFalse(isLeftBehind)
        // For a while: it may have been the Mac's.
        var later = rehearsal
        later.patience = -1
        try install("2.1.360", .goalless)
        try PrivateFile.write([CopyRehearsal.Outcome](), to: folders.rehearsals)
        _ = await later.outcome()
        XCTAssertEqual(runs.count, 2)
        _ = await later.outcome()
        XCTAssertEqual(runs.count, 2, "what a copy lacks is a fact")
        try install("2.1.361", .failing)
        for _ in 1...2 { _ = await later.outcome() }
        XCTAssertEqual(runs.count, 4, "that there was none may pass")
    }

    func testOneThatHangsIsEnded() async throws {
        try install("2.1.360", .hanging)
        var rehearsal = rehearsal
        rehearsal.limit = 1
        let outcome = await rehearsal.outcome()
        XCTAssertEqual(outcome?.lost, [.conversation])
        let pid = try XCTUnwrap(runs.first?.split(separator: " ").first.flatMap { pid_t($0) })
        XCTAssertNil(ProcessIdentity(pid: pid), "it does not go on behind Brow's back")
        XCTAssertFalse(isLeftBehind)
        XCTAssertEqual(runs.count, 1)
    }

    /// A plan that finds the account signed out does not wait for this, and proves nothing.
    func testOneThatIsCutOffIsNoResult() async throws {
        try install("2.1.360", .hanging)
        let rehearsal = rehearsal
        let asked = Task { await rehearsal.outcome() }
        while runs.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        asked.cancel()
        let outcome = await asked.value
        XCTAssertNil(outcome)
        XCTAssertNil(rehearsal.known())
        XCTAssertFalse(isLeftBehind)
    }

    func testAnotherFileIsAnotherVersion() async throws {
        try install("2.1.360", .goalless)
        _ = await rehearsal.outcome()
        try install("2.1.361", .whole)
        let new = await rehearsal.outcome()
        XCTAssertEqual(new?.version, "2.1.361")
        XCTAssertEqual(new?.lost, [])
        XCTAssertEqual(runs.count, 2)
        // Back to the first one, which has had its turn.
        unlink(root.path + "/claude")
        symlink(root.path + "/versions/2.1.360", root.path + "/claude")
        let old = await rehearsal.outcome()
        XCTAssertEqual(old?.lost, [.goal])
        XCTAssertEqual(runs.count, 2)
    }

    func testTwoWhoAskAtOnceGetOneAnswer() async throws {
        try install("2.1.360", .goalless)
        async let one = rehearsal.outcome()
        async let two = rehearsal.outcome()
        let both = await [one, two]
        XCTAssertEqual(both[0], both[1])
        XCTAssertEqual(runs.count, 1)
    }

    func testWhatACutOffRunHasLeftIsCleared() async throws {
        try install("2.1.360", .whole)
        let left = folders.rehearsal.appendingPathComponent("two/projects/boat.jsonl")
        try PrivateFile.write(Data("{}".utf8), to: left)
        let first = await rehearsal.outcome()
        XCTAssertEqual(first?.lost, [])
        XCTAssertFalse(isLeftBehind)
        try PrivateFile.write(Data("{}".utf8), to: left)
        _ = await rehearsal.outcome()
        XCTAssertFalse(isLeftBehind, "also when the answer is known")
        XCTAssertEqual(runs.count, 1)
    }

    func testARealMoveThatBroughtItAlongSettlesIt() async throws {
        try install("2.1.360", .foreign)
        _ = await rehearsal.outcome()
        rehearsal.learn(kept: [.goal, .jobs], by: "2.1.359")
        XCTAssertEqual(rehearsal.known()?.lost, [.goal, .jobs], "another version's")
        rehearsal.learn(kept: [.conversation, .goal], by: "2.1.360")
        XCTAssertEqual(rehearsal.known()?.lost, [.jobs])
        rehearsal.learn(kept: [.jobs], by: "2.1.360")
        let (alarm, allows) = (await rehearsal.alarm(), await rehearsal.allowsMovesByThemselves())
        XCTAssertNil(alarm)
        XCTAssertTrue(allows)
    }

    func testWithoutAClaudeThereIsNothingToSay() async {
        let (alarm, allows) = (await rehearsal.alarm(), await rehearsal.allowsMovesByThemselves())
        XCTAssertNil(alarm)
        XCTAssertFalse(allows)
        XCTAssertFalse(isLeftBehind)
    }

    /// With the Claude Code that is installed, and no way to the network. Run it by hand:
    /// GROVE_LIVE_CLAUDE=1 xctest -XCTest GroveCoreTests.CopyRehearsalTests/testTheInstalledClaudeCode
    func testTheInstalledClaudeCode() async throws {
        guard ProcessInfo.processInfo.environment["GROVE_LIVE_CLAUDE"] == "1" else {
            throw XCTSkip("set GROVE_LIVE_CLAUDE=1 to try the installed Claude Code")
        }
        let proxies = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"]
        for name in proxies { setenv(name, "http://127.0.0.1:9", 1) }
        defer { for name in proxies { unsetenv(name) } }
        var rehearsal = CopyRehearsal(folders: folders)
        let clock = ContinuousClock(), begin = clock.now
        let outcome = await rehearsal.outcome()
        print("\(outcome?.version ?? "?"): \(clock.now - begin), lost: \(outcome?.loss ?? "nothing")")
        XCTAssertEqual(outcome?.lost, [])
        XCTAssertFalse(isLeftBehind)
        // A path outside the account: what Brow did before 0.6, and must never do again unnoticed.
        rehearsal.isLent = false
        let outside = await rehearsal.again()
        print("from outside, lost: \(outside?.loss ?? "nothing")")
        XCTAssertEqual(outside?.lost, [.goal, .jobs, .points])
        XCTAssertFalse(isLeftBehind)
    }
}
