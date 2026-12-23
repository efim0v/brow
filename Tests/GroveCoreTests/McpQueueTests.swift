// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// Which account the `limits` tool names as the next one: the queue's answer, by what Brow last read.
final class McpQueueTests: XCTestCase {
    private var home: McpHome!
    private var work = "", personal = "", spare = ""
    private var store: AccountQueueStore { AccountQueueStore(folders: SessionFolders(root: URL(fileURLWithPath: home.brow))) }

    override func setUpWithError() throws {
        home = try McpHome()
        work = try home.account("work", org: "org-work")
        personal = try home.account("personal", org: "org-personal")
        spare = try home.account("spare", org: "org-spare")
        try home.session(in: work)
        let project = work + "/projects/" + ClaudeService.mangle("/tmp/shop")
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try Data((#"{"type":"assistant","timestamp":"2026-12-22T15:00:00.000Z","message":{"role":"assistant","#
                  + #""model":"claude-opus-5-5","content":[{"type":"text","text":"Aye."}]}}"# + "\n").utf8)
            .write(to: URL(fileURLWithPath: project + "/s-1.jsonl"))
        try home.reading(org: "org-work", week: (97, 54))
        try home.reading(org: "org-personal", week: (98, 5))
    }

    private func next() throws -> String? { store.next(for: try XCTUnwrap(home.context.caller()), context: home.context) }

    func testItIsTheFirstWithRoomForTheSessionsOwnModel() throws {
        try home.reading(org: "org-spare", week: (3, 100), fable: (99, 100))
        XCTAssertNil(try next(), "no queue")
        try store.set(AccountQueue([work, personal, spare]), for: "s-1")
        XCTAssertEqual(try next(), spare, "it works on Opus, and Fable's week is another matter")
        XCTAssertEqual(store.decision(for: try XCTUnwrap(home.context.caller()?.session), context: home.context), .move(spare))
    }

    func testWithoutRoomItIsTheOneThatIsFreeFirst() throws {
        try home.reading(org: "org-spare", week: (100, 9))
        try store.set(AccountQueue([work, personal, spare]), for: "s-1")
        XCTAssertEqual(try next(), personal)
        try store.set(AccountQueue([spare, work], endsOnCredits: true), for: "s-1")
        XCTAssertNil(try next(), "it stays, for the credits")
    }

    func testTheLimitsAreThoseBrowReadLast() throws {
        try home.reading(org: "org-spare", five: (12, 2), week: (3, 100), fable: (99, 100))
        XCTAssertEqual(AccountQueue.Reading.last(configDir: spare, context: home.context), AccountQueue.Reading(windows: [
            .init(.fiveHour, used: 12, resetsAt: home.clock.now.addingTimeInterval(2 * 3600)),
            .init(.week, used: 3, resetsAt: home.clock.now.addingTimeInterval(100 * 3600)),
            .init(.model(try XCTUnwrap(ModelFamily("fable"))), used: 99, resetsAt: home.clock.now.addingTimeInterval(100 * 3600)),
        ]))
        XCTAssertNil(AccountQueue.Reading.last(configDir: home.home + "/nowhere", context: home.context))
    }
}
