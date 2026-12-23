// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// Sessions Brow moved are one conversation; whatever else is copied is not.
final class ConversationsTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_792_000_000)
    private let cwd = "/Users/x/harbor"

    override func setUpWithError() throws { root = try Fixture.tempDir("conversations") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    private func moves(_ list: (String, String, Double)...) -> Conversations {
        Conversations(moves: Dictionary(uniqueKeysWithValues: list.map { ($0.0, RecordedMove(to: $0.1, at: at($0.2))) }))
    }

    func testMovesJoinSessionsIntoOneConversation() {
        let all = moves(("A", "B", 1), ("B", "C", 2))
        XCTAssertEqual(["A", "B", "C", "D"].map(all.root), ["A", "A", "A", "D"])
        XCTAssertEqual(["A", "B", "C", "D"].map(all.current), ["C", "C", "C", "D"])
        XCTAssertEqual(all.grouped(["A", "B", "C", "D"]), ["A": ["A", "B", "C"], "D": ["D"]], "one in the statistics")
        XCTAssertEqual(["A", "B", "C", "D"].map(all.isCopy), [false, true, true, false])
    }

    func testOnlyTheNewestIsListed() {
        let all = moves(("A", "B", 1), ("B", "C", 2))
        func hidden(_ id: String, at minutes: Double, listed: Set<String>) -> Bool {
            all.isSuperseded(id, lastActivity: at(minutes), isListed: listed.contains)
        }
        XCTAssertTrue(hidden("A", at: 0, listed: ["A", "B", "C"]))
        XCTAssertTrue(hidden("A", at: 0, listed: ["A", "C"]), "the one in the middle may be gone")
        XCTAssertFalse(hidden("C", at: 3, listed: ["A", "B", "C"]))
        XCTAssertFalse(hidden("A", at: 0, listed: ["A"]), "the copy was deleted: the old one is all there is")
        XCTAssertFalse(hidden("A", at: 5, listed: ["A", "B", "C"]), "opened again by hand and gone on with")
        XCTAssertFalse(hidden("D", at: 0, listed: ["A", "D"]))
    }

    // MARK: - In the lists

    private func write(_ id: String, _ account: AccountConfig, entrypoint: String = "cli", at minutes: Double) throws {
        let folder = "\(account.configDir)/projects/\(ClaudeService.mangle(cwd))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let time = at(minutes).formatted(.iso8601)
        let line = #"{"type":"user","cwd":"\#(cwd)","entrypoint":"\#(entrypoint)","timestamp":"\#(time)","message":{"role":"user","content":"Paint the boat"}}"#
        try Data((line + "\n").utf8).write(to: URL(fileURLWithPath: "\(folder)/\(id).jsonl"))
        try FileManager.default.setAttributes([.modificationDate: at(minutes)], ofItemAtPath: "\(folder)/\(id).jsonl")
    }

    private func accounts() -> [AccountConfig] {
        ["pear", "plum"].map { AccountConfig(name: $0, configDir: root.appendingPathComponent($0).path) }
    }

    /// Claude Code writes the copy without a terminal, and its first entries say so
    /// (`sdk-cli`): by them the moved session would have been a program's, and gone from every list.
    func testAMovedSessionIsListedOnceAsWhatItIsNow() throws {
        let (all, store) = (accounts(), try HarnessStore(folder: HarnessFolder(root: root.appendingPathComponent("state"))))
        try write("A", all[0], at: 0)
        try write("B", all[1], entrypoint: "sdk-cli", at: 2)
        try write("branch", all[0], at: 1)
        try write("program", all[1], entrypoint: "sdk-cli", at: 3)
        let claude = ClaudeService()
        let read = Conversations.reader(folder: store.db.folder)
        claude.conversations = read
        func lists() -> [[String]] {
            let recent = claude.sessionListing(underRoots: ["/Users/x"], accounts: all, limit: 9)
            XCTAssertEqual(recent.total, recent.sessions.count)
            return [claude.sessions(for: cwd, accounts: all), recent.sessions,
                    claude.allRecentSessions(accounts: all, limit: 9, sinceDays: 3, now: at(60))].map { $0.map(\.id).sorted() }
        }
        XCTAssertEqual(lists(), Array(repeating: ["A", "branch"], count: 3))
        try store.recordMove(from: "A", to: "B", now: at(1.5))
        XCTAssertEqual(lists(), Array(repeating: ["B", "branch"], count: 3))
        XCTAssertNotNil(claude.session(id: "B", cwd: cwd, accounts: all))
        try store.finishMove(from: "A", to: "B", now: at(2.5))
        XCTAssertEqual(lists(), Array(repeating: ["B", "branch"], count: 3))

        // The old one is opened by hand and asks something: two conversations, and both are listed.
        try write("A", all[0], at: 4)
        XCTAssertEqual(lists(), Array(repeating: ["A", "B", "branch"], count: 3))
        _ = try store.ask([HarnessFixture.choice("Which boat?")], from: Asker(id: "A"), now: at(4))
        XCTAssertEqual(read().moves, [:])
        XCTAssertEqual(lists(), Array(repeating: ["A", "B", "branch"], count: 3))
    }

    func testWithoutARecordNothingIsMade() {
        let folder = HarnessFolder(root: root.appendingPathComponent("nowhere"))
        XCTAssertEqual(Conversations.reader(folder: folder)(), Conversations())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.root.path))
    }

    func testTheRecordIsTheOneThatIsThereNow() throws {
        let folder = HarnessFolder(root: root.appendingPathComponent("state")), read = Conversations.reader(folder: folder)
        try HarnessStore(folder: folder).recordMove(from: "A", to: "B", now: now)
        XCTAssertEqual(read().root(of: "B"), "A")
        try FileManager.default.removeItem(at: folder.root)
        XCTAssertEqual(read(), Conversations(), "deleted under the running app")
        try HarnessStore(folder: folder).recordMove(from: "C", to: "D", now: now)
        XCTAssertEqual(read().root(of: "D"), "C")
    }

    func testAMoveIsRememberedLongerThanQuestions() throws {
        let store = try HarnessStore(folder: HarnessFolder(root: root.appendingPathComponent("state")))
        try store.recordMove(from: "A", to: "B", now: now)
        try store.settle(now: at(60 * 24 * 100))
        XCTAssertEqual(try store.conversations().root(of: "B"), "A")
        for day in [500, 502] { try store.settle(now: at(60 * 24 * Double(day))) }
        XCTAssertEqual(try store.conversations(), Conversations())
    }

    func testWhatAConversationWasBeforeIsFoundBackToWhereItWentOnByItself() {
        func move(_ to: String, _ minute: Double) -> RecordedMove { RecordedMove(to: to, at: at(minute)) }
        let moved = Conversations(moves: ["A": move("B", 10), "B": move("C", 20)])
        XCTAssertEqual(moved.earlier(of: "C") { _ in at(5) }, ["B", "A"])
        XCTAssertEqual(moved.earlier(of: "C") { $0 == "B" ? nil : at(5) }, ["B", "A"], "one that is gone hides nothing")
        XCTAssertEqual(moved.earlier(of: "C") { $0 == "A" ? at(11) : at(5) }, ["B"])
        XCTAssertEqual(moved.earlier(of: "C") { $0 == "B" ? at(21) : at(5) }, [])
        XCTAssertEqual(moved.earlier(of: "A") { _ in at(5) }, [])
    }
}
