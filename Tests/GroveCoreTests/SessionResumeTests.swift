// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

/// A closed session opened under another account, in a real terminal under the real `brow run`,
/// with the stand-in for `claude` a move is tested with.
final class SessionResumeTests: XCTestCase {
    private var root: URL!
    private var folders: SessionFolders!
    private var store: HarnessStore!
    private var work: String { root.appendingPathComponent("harbor").path }
    private var first: AccountConfig { AccountConfig(name: "Pear", configDir: root.appendingPathComponent("pear").path) }
    private var second: AccountConfig { AccountConfig(name: "Plum", configDir: root.appendingPathComponent("plum").path) }
    private let session = "aaaaaaaa-0000-4000-8000-000000000001"
    private let screens = Screens()

    /// The terminals a test has opened.
    private final class Screens: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [PtySession] = []
        var last: PtySession? { lock.withLock { all.last } }
        var count: Int { lock.withLock { all.count } }
        func add(_ screen: PtySession) { lock.withLock { all.append(screen) } }
        func close() { lock.withLock { all = [] } }
    }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("resume").path))
        folders = SessionFolders(root: root.appendingPathComponent("state"))
        store = try HarnessStore(folder: HarnessFolder(root: folders.root))
        let fm = FileManager.default
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        for account in [first, second] {
            try fm.createDirectory(atPath: account.configDir + "/sessions", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: project(account), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["hasCompletedOnboarding": true, "projects": [work: ["hasTrustDialogAccepted": true]]])
                .write(to: URL(fileURLWithPath: account.configDir + "/.claude.json"))
        }
        let claude = root.appendingPathComponent("claude")
        try Data(SessionMoverTests.standIn.utf8).write(to: claude)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        try write(session, first, "Paint the boat")
    }

    override func tearDown() {
        screens.last?.send("/exit\n")
        _ = screens.last?.waitForEnd()
        screens.close()
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ id: String, _ account: AccountConfig, _ prompt: String, at time: String = "2026-10-15T00:00:00.000Z",
                       entrypoint: String = "cli") throws {
        try Data(([#"{"type":"user","entrypoint":"\#(entrypoint)","cwd":"\#(work)","sessionId":"\#(id)","message":{"role":"user","content":"\#(prompt)"},"timestamp":"\#(time)"}"#,
                   #"{"type":"assistant","effort":"high","timestamp":"\#(time)","message":{"role":"assistant","#
                    + #""model":"claude-haiku-5-5","content":[{"type":"text","text":"Aye."}]}}"#]
            .joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: transcript(id, account)))
    }

    private func project(_ account: AccountConfig) -> String { "\(account.configDir)/projects/\(ClaudeService.mangle(work))" }
    private func transcript(_ id: String, _ account: AccountConfig) -> String { "\(project(account))/\(id).jsonl" }
    private func mark(_ name: String, _ account: AccountConfig) throws { try Data().write(to: URL(fileURLWithPath: "\(account.configDir)/\(name)")) }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    private func running(_ account: AccountConfig) -> [String] { SessionRegistry.sessions(configDir: account.configDir).map(\.sessionId) }
    private var log: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func mover() throws -> SessionMover {
        var mover = SessionMover(.init(folders: folders, store: store, claude: root.appendingPathComponent("claude").path, tool: try browTool(), home: root.path))
        mover.patience = SessionMover.Patience(end: 5, hangup: 1, prompt: 5, seat: 5, start: 8)
        return mover
    }

    private var opening: SessionMover.Opening {
        let screens = screens, state = folders.root.path
        return { line, _, cwd in
            screens.add(try PtySession("/bin/sh", ["-c", line], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm", "BROW_STATE_DIR": state], cwd: cwd))
        }
    }

    private func plan(_ mover: SessionMover, as account: AccountConfig? = nil, options: ResumeOptions = ResumeOptions()) async throws -> SessionMover.ResumePlan {
        let closed = try XCTUnwrap(mover.closedSession(session, accounts: [first, second]))
        return try await mover.plan(resuming: closed, as: account ?? second, accounts: [first, second], options: options)
    }

    private func problem(_ body: () async throws -> Void) async -> MoveProblem? {
        do { try await body(); return nil } catch { return error as? MoveProblem }
    }

    // MARK: - It opens

    func testACopyOpensUnderTheOtherAccountWithAllThatIsTheConversations() async throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: "\(project(first))/\(session)/subagents", withIntermediateDirectories: true)
        try Data("agent".utf8).write(to: URL(fileURLWithPath: "\(project(first))/\(session)/subagents/agent-1.jsonl"))
        try fm.createDirectory(atPath: "\(first.configDir)/tasks/\(session)", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: "\(first.configDir)/tasks/\(session)/1.json"))
        try AccountQueueStore(folders: folders).set(AccountQueue([first.configDir, second.configDir]), for: session)

        let mover = try mover()
        let journal = try await mover.resume(plan(mover), opening: opening)
        XCTAssertEqual(journal.step, .moved)
        let new = journal.newSession
        XCTAssertEqual(log, ["copy \(new)", "start \(new)"], "the old session was not opened, and the copy made inside its account")
        XCTAssertEqual(running(second), [new])
        XCTAssertTrue(exists(transcript(session, first)), "never taken away")
        XCTAssertFalse(exists(transcript(session, second)), "the name lent for the copy is gone")
        XCTAssertTrue(exists("\(project(second))/\(new)/subagents/agent-1.jsonl"))
        XCTAssertTrue(exists("\(second.configDir)/tasks/\(new)/1.json"), "the list is the copy's own")
        XCTAssertEqual(try store.currentSession(of: session), new)
        XCTAssertNotNil(AccountQueueStore(folders: folders).queue(for: new))
        let screen = try XCTUnwrap(screens.last)
        screen.wait(for: "open plum --resume|\(new)|--effort|high")
        XCTAssertFalse(screen.output.contains("moved to another account"), "it waits for its user")
        XCTAssertNil(journal.gap, "it did not stand still: it was closed")
    }

    func testWhatIsChosenInTheFormWinsOverWhatTheSessionHad() async throws {
        let mover = try mover()
        _ = try await mover.resume(plan(mover, options: ResumeOptions(model: "claude-opus-5-5", effort: "low", areChosen: true)), opening: opening)
        try XCTUnwrap(screens.last).wait(for: "--model|claude-opus-5-5|--effort|low")
    }

    func testTheUsersAnswersAreTheFirstThingItHears() async throws {
        let mover = try mover(), options = ResumeOptions(prompt: "Paint it blue.")
        let journal = try await mover.resume(plan(mover, options: options), opening: opening)
        try XCTUnwrap(screens.last).wait(for: "open plum --resume|\(journal.newSession)|Paint it blue.|--effort|high")
    }

    func testUnderItsOwnAccountItHearsThemToo() async throws {
        let mover = try mover()
        let failure = await mover.reopen(try await plan(mover, as: first, options: ResumeOptions(prompt: "Paint it blue.")), opening: opening)
        XCTAssertNil(failure)
        try XCTUnwrap(screens.last).wait(for: "open pear --resume|\(session)|Paint it blue.")
    }

    func testUnderItsOwnAccountItIsOpenedAsItself() async throws {
        let mover = try mover()
        let plan = try await plan(mover, as: first)
        XCTAssertTrue(plan.isOwn)
        let failure = await mover.reopen(plan, opening: opening)
        XCTAssertNil(failure)
        XCTAssertEqual(running(first), [session])
        XCTAssertEqual(log, ["start \(session)"])
        let second = await mover.reopen(plan, opening: opening)
        XCTAssertEqual(second, MoveProblem.isRunning.description)
        XCTAssertEqual(screens.count, 1)
    }

    /// A move had brought the conversation here, and while it ran it went on with the notes of the
    /// account it came from. So it does when it is opened again, here or under a third account.
    func testAConversationGoesOnWithTheNotesItCameWith() async throws {
        let copy = "bbbbbbbb-0000-4000-8000-000000000002", third = AccountConfig(name: "Fig", configDir: root.appendingPathComponent("fig").path)
        let fm = FileManager.default
        try fm.copyItem(atPath: second.configDir, toPath: third.configDir)
        try write(copy, second, "Paint the boat")
        try store.recordMove(from: session, to: copy)
        try store.finishMove(from: session, to: copy)
        func note(_ account: AccountConfig) throws {
            try fm.createDirectory(atPath: "\(project(account))/memory", withIntermediateDirectories: true)
            try Data("The hull is blue.".utf8).write(to: URL(fileURLWithPath: "\(project(account))/memory/MEMORY.md"))
        }
        let mover = try mover(), accounts = [first, second, third]
        func settings(as account: AccountConfig) async throws -> [String] {
            let closed = try XCTUnwrap(mover.closedSession(copy, accounts: accounts))
            let plan = try await mover.plan(resuming: closed, as: account, accounts: accounts)
            let command = mover.command(plan.move, sessionId: plan.isOwn ? copy : session, as: account, run: "ab12", now: plan.now)
            return command.arguments.filter { $0.contains("autoMemoryDirectory") }
        }
        let none = try await settings(as: second)
        XCTAssertEqual(none, [], "there are no notes")
        try note(first)
        let theirs = [#"{"autoMemoryDirectory":"\#(project(first))/memory"}"#]
        for account in [second, third] {
            let found = try await settings(as: account)
            XCTAssertEqual(found, theirs, account.name)
        }
        try note(second)
        let own = try await settings(as: second)
        XCTAssertEqual(own, [], "the account has notes of its own")
        let kept = try await settings(as: third)
        XCTAssertEqual(kept, [#"{"autoMemoryDirectory":"\#(project(second))/memory"}"#])
    }

    /// A move that was cut off once the copy was made: the copy is the conversation's newest
    /// part, and nobody has opened it.
    func testACopyNobodyHasOpenedYetIsTheSession() async throws {
        let copy = "bbbbbbbb-0000-4000-8000-000000000002"
        // Claude Code makes a copy without a terminal, and writes that into it.
        try write(copy, second, "Paint the boat", entrypoint: "sdk-cli")
        try store.recordMove(from: session, to: copy)
        let mover = try mover()
        let closed = try XCTUnwrap(mover.closedSession(session, accounts: [first, second]))
        XCTAssertEqual(closed.id, copy)
        XCTAssertEqual(closed.configDir, second.configDir)
        // Something was said in the old one since: they are two conversations now.
        try write(session, first, "Paint it red", at: "2099-10-15T00:00:00.000Z")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(600)], ofItemAtPath: transcript(session, first))
        XCTAssertEqual(try mover.closedSession(session, accounts: [first, second])?.id, session)
    }

    // MARK: - It does not

    private func assertUntouched(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(running(first) + running(second), [], file: file, line: line)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project(second)), [], "no copy left", file: file, line: line)
        XCTAssertTrue(exists(transcript(session, first)), file: file, line: line)
        XCTAssertEqual(try store.currentSession(of: session), session, file: file, line: line)
    }

    func testARunningSessionIsNeverOpenedASecondTime() async throws {
        let mover = try mover()
        let ready = try await plan(mover)
        let own = try await plan(mover, as: first)
        _ = await mover.reopen(own, opening: opening)
        let found = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(found, .isRunning)
        let since = await problem { _ = try await mover.resume(ready, opening: self.opening) }
        XCTAssertEqual(since, .isRunning, "also when it was started after the look")
        XCTAssertEqual(screens.count, 1)
    }

    func testAnAccountThatCannotTakeItIsNamedBeforeAnythingIsDone() async throws {
        try mark("signed-out", second)
        let mover = try mover()
        let signedOut = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(signedOut, .signedOut("Plum"))
        try FileManager.default.removeItem(atPath: second.configDir + "/signed-out")
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: URL(fileURLWithPath: second.configDir + "/.claude.json"))
        let untrusted = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(untrusted, .notReady("Plum", .untrusted(folder: work)))
        try assertUntouched()
    }

    func testAFolderThatIsGoneIsSaid() async throws {
        let mover = try mover()
        let closed = try XCTUnwrap(mover.closedSession(session, accounts: [first, second]))
        try FileManager.default.removeItem(atPath: work)
        let gone = await problem { _ = try await mover.plan(resuming: closed, as: self.second, accounts: [self.first, self.second]) }
        XCTAssertEqual(gone, .folderGone(work))
    }

    func testAFailureLeavesTheSessionClosedAndNoCopyBehind() async throws {
        let mover = try mover()
        try mark("no-copy", second)
        let uncopied = try await mover.resume(plan(mover), opening: opening)
        XCTAssertEqual(uncopied.step, .kept)
        XCTAssertTrue(try XCTUnwrap(uncopied.problem).contains("Disk is full"))
        try assertUntouched()
        try FileManager.default.removeItem(atPath: second.configDir + "/no-copy")

        let homeless = try await mover.resume(plan(mover), opening: { _, _, _ in throw GroveError.io("cmux did not answer") })
        XCTAssertEqual(homeless.step, .kept)
        XCTAssertTrue(try XCTUnwrap(homeless.problem).contains("cmux did not answer"))
        try assertUntouched()

        try mark("broken", second)
        let broken = try await mover.resume(plan(mover), opening: opening)
        XCTAssertEqual(broken.step, .kept)
        try assertUntouched()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folders.runs.path).filter { $0.contains(broken.run) && $0.hasSuffix("hold") }, [])
    }

    /// Brow went away between the copy and its start: at the next launch it is as if nothing had
    /// been asked for.
    func testAStartThatWasCutOffIsTakenBack() async throws {
        let mover = try mover()
        let copy = "bbbbbbbb-0000-4000-8000-000000000002"
        try write(copy, second, "Paint the boat")
        try store.recordMove(from: session, to: copy)
        let at = Date().timeIntervalSince1970
        try MoveJournals(folders: folders).write(MoveJournal(
            id: UUID().uuidString.lowercased(), step: .starting, at: at, times: [MoveJournal.Step.copied.rawValue: at],
            mover: ProcessIdentity(pid: 1, startedAt: 1), root: session, oldSession: session, newSession: copy, old: .none, from: first.configDir,
            to: second.configDir, cwd: work, transcript: transcript(session, first), place: nil, run: SupervisorRuns.newID(), wasWorking: false,
            original: nil, copy: nil))
        let settled = await mover.recover()
        XCTAssertEqual(settled.map(\.step), [.kept])
        try assertUntouched()
    }
}
