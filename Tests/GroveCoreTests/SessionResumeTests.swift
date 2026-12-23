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

    func testUnderItsOwnAccountItHearsThemToo() async throws {
        let mover = try mover()
        let failure = await mover.reopen(try await plan(mover, as: first), saying: { _, _ in StartWords(text: "Paint it blue.") {} }, opening: opening)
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

    /// Two clicks, or a click and `brow move`: two processes would write one transcript.
    func testTwoStartsAtOnceOpenItOnce() async throws {
        let (one, other) = (try mover(), try mover())
        let ready = try await plan(one, as: first)
        async let left = one.reopen(ready, opening: opening)
        async let right = other.reopen(ready, opening: opening)
        let ends = await [left, right]
        XCTAssertEqual(ends.filter { $0 == nil }.count, 1)
        let refused = try XCTUnwrap(ends.compactMap { $0 }.first)
        XCTAssertTrue([MoveProblem.alreadyOpening, .isRunning].map(\.description).contains(refused), refused)
        XCTAssertEqual(log, ["start \(session)"])
        XCTAssertEqual(screens.count, 1)
    }

    /// Whatever its own account still asks is the user's to answer: also a login, or a key that
    /// no other account could take over.
    func testItsOwnAccountNeedsNoLoginAndNoLeave() async throws {
        try mark("signed-out", first)
        try mark("asks", first)
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: URL(fileURLWithPath: first.configDir + "/.claude.json"))
        let mover = try mover()
        async let failure = mover.reopen(plan(mover, as: first), opening: opening)
        eventually { screens.last != nil }
        let screen = try XCTUnwrap(screens.last)
        screen.wait(for: "Do you trust this folder?")
        screen.send("yes\n")
        let end = try await failure
        XCTAssertNil(end)
        XCTAssertEqual(running(first), [session])
    }

    func testASessionOnAKeyOpensOnlyWhereItWasAndKeepsItsKey() async throws {
        let file = transcript(session, first)
        try (String(contentsOfFile: file, encoding: .utf8) + #"{"type":"api-request-route","credential":"api-key"}"# + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        let mover = try mover(), screens = screens, state = folders.root.path
        let elsewhere = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(elsewhere, .notOnALogin)
        let failure = await mover.reopen(try await plan(mover, as: first)) { line, _, cwd in
            screens.add(try PtySession("/bin/sh", ["-c", line], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm", "BROW_STATE_DIR": state,
                                                                              "ANTHROPIC_API_KEY": "made-up"], cwd: cwd))
        }
        XCTAssertNil(failure)
        try XCTUnwrap(screens.last).wait(for: "on a key")
    }

    /// What it is told is asked for once it is sure to start, and in the name of the session that hears it.
    func testItIsToldWhatWaitsForIt() async throws {
        let mover = try mover(), heard = Counter()
        let journal = try await mover.resume(plan(mover), saying: { session, account in StartWords(text: "Read \(session) on \(account.name).") { heard.count() } }, opening: opening)
        try XCTUnwrap(screens.last).wait(for: "--resume|\(journal.newSession)|Read \(journal.newSession) on Plum.")
        XCTAssertEqual(heard.value, 1)
        let unasked = Counter()
        try mark("no-copy", second)
        let again = "cccccccc-0000-4000-8000-000000000003"
        try write(again, first, "Paint the mast")
        let closed = try XCTUnwrap(mover.closedSession(again, accounts: [first, second]))
        let failed = try await mover.resume(mover.plan(resuming: closed, as: second, accounts: [first, second]), saying: { _, _ in unasked.count(); return nil }, opening: opening)
        XCTAssertEqual(failed.step, .kept)
        XCTAssertEqual(unasked.value, 0, "they still wait for it")
        try FileManager.default.removeItem(atPath: second.configDir + "/no-copy")
        try mark("broken", second)
        let ended = try await mover.resume(mover.plan(resuming: closed, as: second, accounts: [first, second]),
                                           saying: { _, _ in StartWords(text: "Read.") { heard.count() } }, opening: opening)
        XCTAssertEqual(ended.step, .kept)
        XCTAssertEqual(heard.value, 1, "it did not open, and has not heard them")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var value: Int { lock.withLock { number } }
        func count() { lock.withLock { number += 1 } }
    }

    /// The folder is not trusted there yet: the terminal is new, and the user answers in it.
    func testAQuestionOfClaudeCodesIsAnsweredInTheTerminal() async throws {
        try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: URL(fileURLWithPath: second.configDir + "/.claude.json"))
        var mover = try mover()
        mover.patience.start = 3
        let ready = try await plan(mover)
        for answer in ["no", "yes"] {
            try mark("asks", second)
            let count = screens.count, opening = opening, now = mover
            async let journal = now.resume(ready, opening: opening)
            eventually { screens.count > count }
            let screen = try XCTUnwrap(screens.last)
            screen.wait(for: "Do you trust this folder?")
            // Longer than a start that asks nothing may take.
            if answer == "yes" { try await Task.sleep(nanoseconds: 3_500_000_000) }
            screen.send(answer + "\n")
            let end = try await journal
            XCTAssertEqual(end.step, answer == "yes" ? .moved : .kept)
            guard answer == "no" else { return XCTAssertEqual(running(second), [end.newSession]) }
            XCTAssertEqual(end.problem, "Claude Code asked something in the terminal first, and was closed there.")
            try assertUntouched()
        }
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
        XCTAssertFalse(exists(second.configDir + "/tasks"), "nor anything that came with it", file: file, line: line)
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

    private func openByHand(_ account: AccountConfig) throws -> PtySession {
        let terminal = try PtySession(root.appendingPathComponent("claude").path, ["--resume", session],
                                      environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm", "CLAUDE_CONFIG_DIR": account.configDir], cwd: work)
        terminal.wait(for: "open \((account.configDir as NSString).lastPathComponent)")
        return terminal
    }

    /// The copy of a long conversation takes a while, and so does a terminal.
    func testOneThatIsOpenedByHandMeanwhileKeepsTheConversation() async throws {
        let mover = try mover()
        let ready = try await plan(mover)
        try mark("slow-copy", second)
        async let journal = mover.resume(ready, opening: opening)
        eventually { log.contains("copying") }
        let byHand = try openByHand(first)
        try FileManager.default.removeItem(atPath: second.configDir + "/slow-copy")
        let first = try await journal
        XCTAssertEqual(first.step, .kept)
        XCTAssertEqual(first.problem, MoveProblem.isRunning.description)
        XCTAssertEqual(screens.count, 0, "no terminal was opened for it")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project(second)), [], "and no copy left")
        XCTAssertEqual(try store.currentSession(of: session), session)
        byHand.send("/exit\n")
        _ = byHand.waitForEnd()

        let screens = screens, state = folders.root.path
        let hands = Screens(), account = self.first
        let slow: SessionMover.Opening = { line, _, cwd in
            hands.add(try self.openByHand(account))
            screens.add(try PtySession("/bin/sh", ["-c", line], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm", "BROW_STATE_DIR": state], cwd: cwd))
        }
        let late = try await mover.resume(ready, opening: slow)
        XCTAssertEqual(late.step, .kept)
        XCTAssertEqual(late.problem, MoveProblem.isRunning.description)
        XCTAssertEqual(running(second), [])
        XCTAssertEqual(running(self.first), [session])
        hands.last?.send("/exit\n")
        _ = hands.last?.waitForEnd()
    }

    /// Accounts can share a project's folder: then a third one may run the very session.
    func testARunUnderAThirdAccountCounts() async throws {
        let third = AccountConfig(name: "Fig", configDir: root.appendingPathComponent("fig").path)
        try FileManager.default.createDirectory(atPath: third.configDir + "/sessions", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: third.configDir + "/projects", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: project(third), withDestinationPath: project(first))
        let mover = try mover()
        let closed = try XCTUnwrap(mover.closedSession(session, accounts: [first, second, third]))
        let ready = try await mover.plan(resuming: closed, as: second, accounts: [first, second, third])
        let own = try await mover.plan(resuming: closed, as: first, accounts: [first, second, third])
        let byHand = try openByHand(third)
        let found = await problem { _ = try await mover.resume(ready, opening: self.opening) }
        XCTAssertEqual(found, .isRunning)
        let again = await mover.reopen(own, opening: opening)
        XCTAssertEqual(again, MoveProblem.isRunning.description)
        XCTAssertEqual(screens.count, 0)
        byHand.send("/exit\n")
        _ = byHand.waitForEnd()
    }

    /// The account's folder for this project is a link to nothing: Claude Code would copy into
    /// nowhere and say that all went well.
    func testAFolderThatIsALinkToNothingIsNamed() async throws {
        try FileManager.default.removeItem(atPath: project(second))
        try FileManager.default.createSymbolicLink(atPath: project(second), withDestinationPath: root.path + "/nowhere")
        let mover = try mover()
        let found = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(found, .notReady("Plum", .brokenLink))
        XCTAssertTrue(try XCTUnwrap(found).description.contains("Settings"))
        XCTAssertEqual(log, [])
    }

    func testACopyThatWasNeverWrittenIsNotACopy() async throws {
        let mover = try mover()
        let ready = try await plan(mover)
        try mark("says-it-copied", second)
        let journal = try await mover.resume(ready, opening: opening)
        XCTAssertEqual(journal.step, .kept)
        XCTAssertNil(journal.times[MoveJournal.Step.copied.rawValue])
        XCTAssertTrue(try XCTUnwrap(journal.problem).contains("it wrote nothing"), journal.problem ?? "")
        XCTAssertEqual(screens.count, 0)
        try assertUntouched()
    }

    func testAnAccountThatCannotTakeItIsNamedBeforeAnythingIsDone() async throws {
        try mark("signed-out", second)
        let mover = try mover()
        let signedOut = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(signedOut, .signedOut("Plum"))
        try FileManager.default.removeItem(atPath: second.configDir + "/signed-out")
        try Data("{}".utf8).write(to: URL(fileURLWithPath: second.configDir + "/.claude.json"))
        let new = await problem { _ = try await self.plan(mover) }
        XCTAssertEqual(new, .notReady("Plum", .neverOpened))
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
        let fm = FileManager.default
        try fm.createDirectory(atPath: "\(first.configDir)/tasks/\(session)", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: "\(first.configDir)/tasks/\(session)/1.json"))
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
        XCTAssertTrue(broken.wasClosed)
        XCTAssertNil(broken.added)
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
            mover: ProcessIdentity(pid: 1, startedAt: 1), root: session, oldSession: session, newSession: copy, old: .nobody, from: first.configDir,
            to: second.configDir, cwd: work, transcript: transcript(session, first), place: nil, run: SupervisorRuns.newID(), wasWorking: false,
            original: nil, copy: nil))
        let settled = await mover.recover()
        XCTAssertEqual(settled.map(\.step), [.kept])
        try assertUntouched()
    }

    /// Brow went away while the copy started, and comes back the next day. The supervisor had
    /// opened the copy all the same: with something said in it, it is the conversation.
    func testADayLaterTheConversationIsWhereItWentOn() async throws {
        let mover = try mover(), copy = "bbbbbbbb-0000-4000-8000-000000000002", made = Date(timeIntervalSinceNow: -24 * 3600)
        for (isUsed, old, knows) in [(true, ProcessIdentity(pid: 99_999, startedAt: 1), true), (true, .nobody, true),
                                     (true, ProcessIdentity(pid: 99_999, startedAt: 1), false), (false, ProcessIdentity(pid: 99_999, startedAt: 1), true)] {
            try write(copy, second, "Paint the boat", at: isUsed ? made.addingTimeInterval(60).formatted(.iso8601) : "2026-10-15T00:00:00.000Z")
            try store.recordMove(from: session, to: copy)
            let at = made.timeIntervalSince1970
            // A journal that could not be written any more knows nothing of the copy.
            try MoveJournals(folders: folders).write(MoveJournal(
                id: UUID().uuidString.lowercased(), step: knows ? .starting : .ending, at: at, times: knows ? [MoveJournal.Step.copied.rawValue: at] : [:],
                mover: ProcessIdentity(pid: 1, startedAt: 1), root: session, oldSession: session, newSession: copy, old: old, from: first.configDir,
                to: second.configDir, cwd: work, transcript: transcript(session, first), place: nil, run: SupervisorRuns.newID(), wasWorking: false,
                original: nil, copy: nil))
            let settled = await mover.recover()
            XCTAssertEqual(settled.map(\.step), [isUsed ? .moved : .lost])
            XCTAssertEqual(try store.currentSession(of: session), isUsed ? copy : session, "where the lists have it")
            XCTAssertEqual(exists(transcript(copy, second)), isUsed)
            XCTAssertTrue(exists(transcript(session, first)))
            try? store.cancelMove(from: session)
            try? FileManager.default.removeItem(atPath: transcript(copy, second))
        }
    }
}
