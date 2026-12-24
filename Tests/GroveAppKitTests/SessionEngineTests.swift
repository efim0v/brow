// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveAppKit
@testable import GroveCore

/// What the app is told of a move, from the journal the engine leaves.
final class SessionEngineTests: XCTestCase {
    func testAllThatAMoveHasCostIsSaidHoweverItEnded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = SessionFolders(root: root.appendingPathComponent("state")), store = try HarnessStore(folder: HarnessFolder(root: folders.root))
        let engine = SessionEngine(folders: folders) {
            SessionMover(.init(folders: folders, store: store, claude: "/usr/bin/false", tool: URL(fileURLWithPath: "/usr/bin/false"), home: root.path))
        }
        let nobody = ProcessIdentity(pid: 99_999, startedAt: 1), both = "One thing did not come along. Another was stopped."
        for (running, end) in [("new", MoveEnd.moved(session: "new", pause: nil, note: both)),
                               ("old", .returned("The session did not start.", note: both))] {
            let (from, to) = (root.appendingPathComponent(running + "/work"), root.appendingPathComponent(running + "/personal"))
            // Which of the two runs: this process, as far as anybody can tell.
            let sessions = (running == "new" ? to : from).appendingPathComponent("sessions")
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            try Data(#"{"pid":\#(getpid()),"sessionId":"\#(running)","cwd":"/ws","kind":"interactive","status":"idle"}"#.utf8)
                .write(to: sessions.appendingPathComponent("\(getpid()).json"))
            var journal = MoveJournal(id: UUID().uuidString.lowercased(), step: .starting, at: Date().timeIntervalSince1970, times: [:], mover: nobody,
                                      root: "old", oldSession: "old", newSession: "new", old: nobody, from: from.path, to: to.path, cwd: "/ws",
                                      transcript: from.path + "/old.jsonl", place: nil, run: "ab12", wasWorking: false, original: nil, copy: nil)
            journal.problem = running == "old" ? "The session did not start." : nil
            journal.notes = ["One thing did not come along.", "Another was stopped."]
            try MoveJournals(folders: folders).write(journal)
            let ends = await engine.recover().map(\.end)
            XCTAssertEqual(ends, [end])
        }
        // Asked at every opening of the panel: without a move to settle nothing is made ready for one.
        let idle = SessionEngine(folders: folders) { XCTFail("nothing is left to settle"); throw CancellationError() }
        let none = await idle.recover()
        XCTAssertTrue(none.isEmpty)
    }
}
