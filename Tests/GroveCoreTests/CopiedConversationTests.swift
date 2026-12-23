// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class CopiedConversationTests: XCTestCase {
    private func compare(_ original: [String], _ copy: [String]) throws -> CopiedConversation {
        let folder = try Fixture.tempDir("copied")
        let paths = try zip(["A.jsonl", "B.jsonl"], [original, copy]).map { name, lines in
            let file = folder.appendingPathComponent(name)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
            return file.path
        }
        return CopiedConversation.compare(original: paths[0], copy: paths[1])
    }

    private let point = #"{"type":"file-history-snapshot","messageId":"m1","snapshot":{}}"#
    private let outside = #"{"type":"user","remoteSourced":true,"message":{"role":"user","content":"Aye"}}"#
    private func made(_ id: String, _ kind: String = "recurring") -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"Scheduled \#(kind) job \#(id) (Every 2 minutes). Session-only"}]}}"#
    }
    private func deleted(_ id: String) -> String {
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"CronDelete","input":{"id":"\#(id)"}}]}}"#
    }

    func testClaudeCodesMarkOnACopyFromOutside() throws {
        XCTAssertFalse(try compare([point], [point]).isFromOutside)
        XCTAssertTrue(try compare([point], [outside]).isFromOutside)
        XCTAssertFalse(try compare([outside], [outside]).isFromOutside, "the original has it already: this copy lost nothing")
        let quoted = #"{"type":"user","message":{"role":"user","content":"What does \"remoteSourced\":true mean?"}}"#
        XCTAssertFalse(try compare([point], [quoted]).isFromOutside)
    }

    func testThePointsAreMissedOnlyWhenAllAreGone() throws {
        XCTAssertTrue(try compare([point, point], [outside]).lostPoints)
        XCTAssertFalse(try compare([point, point], [point]).lostPoints)
        XCTAssertFalse(try compare([], []).lostPoints)
    }

    func testJobsAreThereUntilTheyAreDeleted() throws {
        XCTAssertTrue(try compare([], [made("ab12")]).hasJobs)
        XCTAssertFalse(try compare([], [made("ab12"), deleted("ab12")]).hasJobs)
        XCTAssertTrue(try compare([], [made("ab12"), made("cd34"), deleted("ab12")]).hasJobs)
        XCTAssertFalse(try compare([], [made("ab12", "one-shot")]).hasJobs, "it may have run by now")
        let carried = #"{"type":"attachment","attachment":{"type":"session_cron_carry","tasks":[{"id":"ab12","cron":"* * * * *","prompt":"Look","recurring":true,"createdAt":1}]}}"#
        XCTAssertTrue(try compare([], [carried]).hasJobs)
        XCTAssertFalse(try compare([], [carried, deleted("ab12")]).hasJobs)
    }
}
