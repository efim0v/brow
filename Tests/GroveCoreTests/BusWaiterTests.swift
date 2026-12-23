// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `brow bus wait` as Claude Code runs it: real processes, below one that stands for Claude Code.
final class BusWaiterTests: XCTestCase {
    private var fixture: HarnessFixture!
    private var bus: Bus!
    private var claudes: [FakeClaude] = []

    override func setUpWithError() throws {
        fixture = try HarnessFixture()
        bus = try .open(folder: fixture.folder)
    }

    override func tearDown() {
        claudes.forEach { $0.end() }
        claudes = []
        bus = nil
        fixture = nil
    }

    /// A shell with the record of a session. It starts what it is told to, like a hook.
    private final class FakeClaude {
        let process = Process()
        let id: String
        private let input = Pipe()
        private let root: URL
        private let folder: URL
        private var hooks = 0

        init(_ id: String, folder name: String, _ fixture: HarnessFixture) throws {
            self.id = id
            root = fixture.root
            folder = fixture.root.appendingPathComponent(id)
            let sessions = root.appendingPathComponent(".claude/sessions")
            for made in [folder, sessions] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "while read -r line; do eval \"$line\"; done"]
            process.environment = ["BROW_STATE_DIR": fixture.folder.root.path, "HOME": root.path, "CFFIXED_USER_HOME": root.path, "PATH": "/usr/bin:/bin",
                                   "CLAUDE_CODE_ENTRYPOINT": "cli"]
            process.standardInput = input
            process.standardError = FileHandle.nullDevice
            try process.run()
            try record(id: id, folder: name)
        }

        var asker: Asker { Asker(id: id, configDir: root.path + "/.claude", cwd: "/work/x", process: ProcessIdentity(pid: process.processIdentifier)) }

        func record(id: String, folder name: String, status: String = "idle") throws {
            let record: [String: Any] = ["pid": Int(process.processIdentifier), "sessionId": id, "cwd": "/work/\(name)", "status": status,
                                         "kind": "interactive", "entrypoint": "cli"]
            try JSONSerialization.data(withJSONObject: record)
                .write(to: root.appendingPathComponent(".claude/sessions/\(process.processIdentifier).json"), options: .atomic)
        }

        /// Runs `brow bus wait` in the background; the number of the hook.
        func hook(_ event: String = "Stop", mode: String? = "default", environment: String = "") throws -> Int {
            hooks += 1
            var object = ["hook_event_name": event, "session_id": id]
            object["permission_mode"] = mode
            try JSONSerialization.data(withJSONObject: object).write(to: folder.appendingPathComponent("\(hooks).json"))
            let path = folder.path + "/\(hooks)"
            let command = "(\(environment) '\(try HarnessFixture.tool().path)' bus wait < '\(path).json' 2> '\(path).text'; echo $? > '\(path).code') &\n"
            input.fileHandleForWriting.write(Data(command.utf8))
            return hooks
        }

        /// How a hook ended; nil while it runs.
        func code(_ hook: Int) -> Int32? { read("\(hook).code").flatMap { Int32($0) } }
        func text(_ hook: Int) -> String? { read("\(hook).text") }
        private func read(_ name: String) -> String? {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func end() {
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    private func claude(_ id: String, folder: String) throws -> FakeClaude {
        let claude = try FakeClaude(id, folder: folder, fixture)
        claudes.append(claude)
        return claude
    }

    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) throws {
        for _ in 0..<1_200 {
            if try condition() { return }
            usleep(25_000)
        }
        XCTFail("not in 30 seconds: \(what)", file: file, line: line)
    }

    private func waits(_ claude: FakeClaude, _ count: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        try eventually("\(count) wait", file: file, line: line) {
            try bus.store.db.rows("SELECT waiter_pid, waiter_started FROM waiter WHERE pid=?", [.int(Int64(claude.process.processIdentifier))])
                .filter { $0.process("waiter_pid", "waiter_started")?.isRunning ?? false }.count == count
        }
    }

    /// Two sessions that have ended a turn each, with somebody by each of them.
    private func two() throws -> (media: FakeClaude, sync: FakeClaude) {
        let (media, sync) = (try claude("media-1", folder: "media-upload"), try claude("sync-1", folder: "offline-sync"))
        for one in [media, sync] {
            _ = try one.hook()
            try waits(one, 1)
        }
        return (media, sync)
    }

    // MARK: -

    func testAMessageWakesAndTheReserveTakesOver() throws {
        let (media, sync) = try two()
        let second = try sync.hook()
        try waits(sync, 2)
        let third = try sync.hook()
        try eventually("two are enough") { sync.code(third) == 0 }
        XCTAssertEqual(try bus.store.hearing(), [try XCTUnwrap(media.asker.process), try XCTUnwrap(sync.asker.process)])
        XCTAssertEqual(try bus.store.hearingSessions(), ["media-1", "sync-1"])

        _ = try bus.send(Letter(to: "offline-sync", "The API moved."), by: media.asker)
        _ = try bus.send(Letter(to: "offline-sync", "Is the schema final? SECRET", asks: true), by: media.asker)
        try eventually("the first wakes the session") { sync.code(1) == BusWaiter.wakes }
        XCTAssertEqual(sync.text(1), "Brow: 2 messages from media-upload wait. Call \"around\".")
        XCTAssertNil(sync.code(second), "the second is there for what comes meanwhile")

        // It is the first one now, and there is room behind it.
        let fourth = try sync.hook()
        try waits(sync, 2)
        XCTAssertNil(sync.code(fourth))
        XCTAssertEqual(try bus.takeMail(for: sync.asker).mail.messages.count, 2)
        _ = try bus.send(Letter(to: "offline-sync", "And the index?", asks: true), by: media.asker)
        try eventually("the second wakes it too") { sync.code(second) == BusWaiter.wakes }
        XCTAssertNil(sync.code(fourth))
        XCTAssertNil(media.code(1))
    }

    /// One wake for the answers of the user, whoever is running: the app writes them down and does
    /// nothing else.
    func testAnswersOfTheUserWakeTheSessionThatAsked() throws {
        let (media, sync) = try two()
        let store = try HarnessStore(folder: fixture.folder)
        let asked = try store.ask([HarnessFixture.choice("SECRET one?"), HarnessFixture.choice("SECRET two?")], from: media.asker)
        try store.answer(asked[0].id, with: Reply(.picks([.option("1")])), pause: 1)
        try store.answer(asked[1].id, with: Reply(.picks([.option("1")])), pause: 0.9)
        try eventually("it is woken") { media.code(1) == BusWaiter.wakes }
        XCTAssertTrue(["Brow: 2 answers from the user wait. Call \"answers\".", "Brow: 1 answer from the user waits. Call \"answers\"."].contains(media.text(1)),
                      media.text(1) ?? "")
        XCTAssertNil(sync.code(1))
    }

    /// The turn of a session comes when the holder's processes are gone, and nobody else looks.
    func testTheHoldersDeathWakesTheNextInLine() throws {
        let (media, sync) = try two()
        guard case .held = try bus.reserve(Wish("staging", minutes: 60, for: "e2e", about: "one deploy at a time"), by: media.asker),
              case .waiting = try bus.reserve(Wish("staging", minutes: 5, for: "deploy"), by: sync.asker) else { return XCTFail("no line") }
        _ = try bus.release("staging", by: media.asker)
        try eventually("its turn has come") { sync.code(1) == BusWaiter.wakes }
        XCTAssertEqual(sync.text(1), "Brow: staging is free and kept for you for 10 minutes. Call \"reserve\".")

        // A command this time, killed with all it had started.
        _ = try bus.release("staging", by: sync.asker)
        let (holder, _) = try fixture.launch(["bus", "with", "staging", "--minutes", "5", "--for", "e2e", "--", "/bin/sleep", "60"])
        var command: ProcessIdentity?
        try eventually("it runs") {
            command = try bus.look().board.holds["staging"]?.run?.command
            return command != nil
        }
        let next = try sync.hook()
        try waits(sync, 1)
        guard case .waiting = try bus.reserve(Wish("staging", minutes: 5, for: "deploy"), by: sync.asker) else { return XCTFail("no line") }
        usleep(300_000)
        kill(holder.processIdentifier, SIGKILL)
        holder.waitUntilExit()
        usleep(200_000)
        XCTAssertNil(sync.code(next), "the command still uses it")
        kill(try XCTUnwrap(command).pid, SIGKILL)
        try eventually("its turn has come again") { sync.code(next) == BusWaiter.wakes }
    }

    func testItEndsWithItsSessionAndWhenItIsSwitchedOff() throws {
        let (media, sync) = try two()
        _ = try sync.hook()
        try waits(sync, 2)
        kill(media.process.processIdentifier, SIGKILL)
        media.process.waitUntilExit()
        try waits(media, 0)
        XCTAssertEqual(try bus.store.hearingSessions(), ["sync-1"])

        let switches = McpSwitches(folder: fixture.folder.root.path)
        try switches.set(.messages, on: false)
        usleep(300_000)
        XCTAssertNil(sync.code(1), "it still waits for the user's answers")
        try switches.letClaudeIn(false)
        try eventually("both have gone, and quietly") { sync.code(1) == 0 && sync.code(2) == 0 }
        XCTAssertEqual(sync.text(1), "")
        let late = try sync.hook()
        try eventually("and none comes") { sync.code(late) == 0 }

        try switches.letClaudeIn(true)
        try switches.set(account: fixture.root.path + "/.claude", .leaving)
        let other = try sync.hook()
        try eventually("nor in an account that is left out") { sync.code(other) == 0 }
    }

    /// Deleted under those who sit there, the store is left: they would never hear anything again.
    func testItEndsWhenTheStoreIsDeleted() throws {
        let one = try claude("media-1", folder: "media-upload")
        _ = try one.hook()
        try waits(one, 1)
        _ = try one.hook()
        try waits(one, 2)
        let files = FileManager.default, folder = fixture.folder.root
        // The file they watch as the last one.
        for name in try files.contentsOfDirectory(atPath: folder.path).sorted(by: >) { try files.removeItem(at: folder.appendingPathComponent(name)) }
        try eventually("both have gone") { one.code(1) == 0 && one.code(2) == 0 }
        XCTAssertFalse(files.fileExists(atPath: fixture.folder.database.path), "and made no new one")

        bus = try .open(folder: fixture.folder)
        let next = try one.hook()
        try waits(one, 1)
        XCTAssertNil(one.code(next), "the next turn's sits by the new one")
    }

    /// Claude Code was closed before it had read what woke it: it is told again.
    func testAStartedSessionIsWokenAgainForTheSameAnswer() throws {
        let one = try claude("media-1", folder: "media-upload")
        let asked = try bus.store.ask([NewQuestion(title: "Keep the old table?", why: "It is 2 GB.", kind: .choice,
                                                   parts: [.init(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")])])], from: one.asker)
        try bus.store.answer(asked[0].id, with: Reply(.picks([.option("1")])), pause: 0)
        try bus.store.db.run("UPDATE answer SET knocks=9, sent_at=?", [SQLValue(Date())])
        let stop = try one.hook()
        try waits(one, 1)
        XCTAssertNil(one.code(stop), "told often enough")
        let start = try one.hook("SessionStart", mode: nil)
        try eventually("one of the two wakes it") { [stop, start].contains { one.code($0) == BusWaiter.wakes } }
    }

    func testOnlyInATerminal() throws {
        let one = try claude("media-1", folder: "media-upload")
        for entry in ["sdk-cli", "claude-vscode", ""] {
            let hook = try one.hook("SessionStart", environment: "CLAUDE_CODE_ENTRYPOINT='\(entry)'")
            try eventually("at once: \(entry)") { one.code(hook) == 0 }
        }
        XCTAssertEqual(try bus.store.hearing(), [])
    }

    /// Two conversations, one process.
    func testClearLeavesTheWaiterWhereItIs() throws {
        let (media, sync) = try two()
        try sync.record(id: "sync-2", folder: "offline-sync")
        let start = try sync.hook("SessionStart", mode: nil)
        try waits(sync, 2)
        XCTAssertNil(sync.code(start))
        try eventually("the new one has the name") { try bus.look().board.name(of: "sync-2") == "offline-sync" }
        XCTAssertEqual(try bus.look().board.members["sync-2"]?.mode, "default", "and asks as before: it is the same process")
        _ = try bus.send(Letter(to: "offline-sync", "Still there?", asks: true), by: media.asker)
        try eventually("it is woken") { sync.code(1) == BusWaiter.wakes }
    }

    /// So much of the 5-hour limit of the account is used, as Brow has read it.
    private func use(_ percent: Double) throws {
        try JSONSerialization.data(withJSONObject: ["oauthAccount": ["organizationUuid": "org-1", "emailAddress": "someone@example.com"]])
            .write(to: fixture.root.appendingPathComponent(".claude.json"))
        let store = LimitSnapshotStore(directory: fixture.folder.root.path)
        var file = store.loadFile()
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        file.snapshots["org-1"] = LimitSnapshot(organizationUuid: "org-1", fetchedAt: Date(),
                                                fiveHour: CapturedWindow(usedPercentage: percent, resetsAt: reset), sevenDay: nil, scoped: [])
        try store.saveFile(file)
    }

    /// A turn would fail there. It is woken when there is room again, and nothing is lost.
    func testAFullAccountIsLeftAlone() throws {
        let (media, sync) = try two()
        try use(100)
        _ = try bus.send(Letter(to: "offline-sync", "Is the schema final?", asks: true), by: media.asker)
        usleep(1_000_000)
        XCTAssertNil(sync.code(1))
        try use(3)
        // Any change makes it look, and otherwise it looks at the time of the reset.
        _ = try bus.send(Letter(to: "offline-sync", "And the index?"), by: media.asker)
        try eventually("it is woken") { sync.code(1) == BusWaiter.wakes }
        XCTAssertEqual(sync.text(1), "Brow: 2 messages from media-upload wait. Call \"around\".")
    }

    /// Near the end of a limit another session's word waits for the reset, and the user's answer does not.
    func testTheLastOfALimitIsTheUsers() throws {
        let (media, sync) = try two()
        let asked = try bus.store.ask([NewQuestion(title: "Keep the old table?", why: "It is 2 GB.", kind: .choice,
                                                   parts: [.init(options: [.init(key: "1", text: "Yes"), .init(key: "2", text: "No")])])], from: sync.asker)
        try use(97)
        _ = try bus.send(Letter(to: "offline-sync", "Is the schema final?", asks: true), by: media.asker)
        usleep(1_000_000)
        XCTAssertNil(sync.code(1))
        try bus.store.answer(asked[0].id, with: Reply(.picks([.option("1")])), pause: 0)
        try eventually("it is woken") { sync.code(1) == BusWaiter.wakes }
        XCTAssertEqual(sync.text(1), "Brow: 1 answer from the user waits. Call \"answers\".\nBrow: 1 message from media-upload waits. Call \"around\".")
    }

    func testABrokenStoreIsNoTrouble() throws {
        bus = nil
        for name in try FileManager.default.contentsOfDirectory(atPath: fixture.folder.root.path) {
            try FileManager.default.removeItem(at: fixture.folder.root.appendingPathComponent(name))
        }
        try Data(repeating: 7, count: 9000).write(to: fixture.folder.database)
        let one = try claude("media-1", folder: "media-upload")
        let hook = try one.hook()
        try eventually("it goes") { one.code(hook) == 0 }
        XCTAssertEqual(one.text(hook), "")
    }
}
