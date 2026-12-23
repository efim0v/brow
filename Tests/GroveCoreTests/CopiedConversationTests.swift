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
        XCTAssertEqual(try compare([point, point], [outside]).lost, [.points])
        XCTAssertEqual(try compare([point, point], [point]).lost, [])
        XCTAssertEqual(try compare([], []).lost, [])
    }

    private func hasJobs(_ lines: [String]) throws -> Bool { try compare(lines, lines).kept.contains(.jobs) }

    func testJobsAreThereUntilTheyAreDeleted() throws {
        XCTAssertTrue(try hasJobs([made("ab12")]))
        XCTAssertFalse(try hasJobs([made("ab12"), deleted("ab12")]))
        XCTAssertTrue(try hasJobs([made("ab12"), made("cd34"), deleted("ab12")]))
        XCTAssertFalse(try hasJobs([made("ab12", "one-shot")]), "it may have run by now")
        let carried = #"{"type":"attachment","attachment":{"type":"session_cron_carry","tasks":[{"id":"ab12","cron":"* * * * *","prompt":"Look","recurring":true,"createdAt":1}]}}"#
        XCTAssertTrue(try hasJobs([carried]))
        XCTAssertFalse(try hasJobs([carried, deleted("ab12")]))
    }

    private func goal(met: Bool = false) -> String {
        #"{"type":"attachment","attachment":{"type":"goal_status","met":\#(met),"condition":"The boat is green."}}"#
    }

    func testWhatTheOriginalHasAndTheCopyHasNotIsLost() throws {
        XCTAssertEqual(try compare([made("ab12"), goal(), point], [point]).lost, [.conversation, .goal, .jobs])
        XCTAssertEqual(try compare([goal()], [goal()]).kept, [.goal])
        XCTAssertEqual(try compare([goal(), goal(met: true)], []).lost, [], "reached, it is over")
        XCTAssertEqual(try compare([goal(), made("ab12")], [goal(), made("ab12"), outside]).lost, [.goal, .jobs],
                       "Claude Code does not take up what it has marked")
    }

    /// What is not copied, and is not missed: Claude Code has written down again what still holds.
    func testBeforeACompactionOnlyThePointsCount() throws {
        let boundary = #"{"type":"system","subtype":"compact_boundary"}"#
        XCTAssertEqual(try compare([goal(), made("ab12"), boundary], [boundary]).lost, [])
        XCTAssertEqual(try compare([point, boundary, goal()], [boundary]).lost, [.goal, .points])
    }
}
