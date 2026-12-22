// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class SessionLineageTests: XCTestCase {
    private func transcript(_ id: String, _ lines: [String]) throws -> String {
        let file = try Fixture.tempDir("lineage").appendingPathComponent(id + ".jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return file.path
    }

    private func derived(_ id: String, from: [(String, String)]) -> String {
        let sessions = from.map { #"{"type":"claude_code_session","id":"\#($0.0)","via":"\#($0.1)"}"# }.joined(separator: ",")
        return #"{"type":"derived-from","v":1,"sessionId":"\#(id)","sessions":[\#(sessions)]}"#
    }

    private let filler = #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "x", count: 1000))"}}"#

    // MARK: - Reading

    func testAConversationKeepsTheNameOfItsFirstSessionThroughEveryCopy() throws {
        let path = try transcript("C", [filler, derived("C", from: [("A", "fork"), ("B", "fork")]), filler])
        let lineage = try XCTUnwrap(SessionLineage.read(transcript: path))
        XCTAssertEqual(lineage.root, "A")
        XCTAssertEqual(lineage.ancestors.map(\.id), ["A", "B"])
        XCTAssertEqual(SessionLineage.read(transcript: try transcript("A", [filler]))?.root, "A")
        XCTAssertNil(SessionLineage.read(transcript: "/nowhere/A.jsonl"))
    }

    /// The record stands at the top of a copy; a long one has megabytes after it.
    func testTheRecordIsFoundAtTheTopOfALongTranscript() throws {
        let path = try transcript("B", [derived("B", from: [("A", "fork")])] + Array(repeating: filler, count: 3000))
        XCTAssertEqual(SessionLineage.read(transcript: path)?.root, "A")
    }

    func testCompactNamesTheSessionItselfWhichIsNoAncestor() throws {
        let path = try transcript("B", [derived("B", from: [("A", "fork"), ("B", "compact")])])
        XCTAssertEqual(SessionLineage.read(transcript: path)?.ancestors, [.init(id: "A", via: "fork")])
    }

    func testAnEntryThatOnlyQuotesTheRecordIsNotOne() throws {
        let quote = #"{"type":"user","message":{"content":"{\"type\":\"derived-from\"}"},"toolUseResult":{"type":"derived-from","sessions":[{"id":"X"}]}}"#
        XCTAssertEqual(SessionLineage.read(transcript: try transcript("B", [quote]))?.root, "B")
    }

    func testACopyWithoutARecordStillSaysWhereItsEntriesCameFrom() throws {
        let path = try transcript("B", [#"{"type":"user","forkedFrom":{"sessionId":"A","messageUuid":"m"}}"#])
        XCTAssertEqual(SessionLineage.read(transcript: path)?.root, "A")
    }

    // MARK: - One conversation in lists

    private func member(_ id: String, from: [(String, String)] = [], at seconds: TimeInterval, made: TimeInterval? = nil,
                        live: Bool = false) -> Conversations.Member {
        .init(id: id, lineage: SessionLineage(sessionId: id, ancestors: from.map { .init(id: $0.0, via: $0.1) }),
              lastActivity: Date(timeIntervalSince1970: seconds), startedAt: made.map(Date.init(timeIntervalSince1970:)), isLive: live)
    }

    func testAfterMovesOnlyTheNewestIsListedAndTheConversationCountsOnce() {
        let a = member("A", at: 100)
        let b = member("B", from: [("A", "fork")], at: 200, made: 101)
        let c = member("C", from: [("A", "fork"), ("B", "fork")], at: 300, made: 201, live: true)
        let other = member("D", at: 50)
        XCTAssertEqual(Conversations.superseded([a, b, c, other]), ["A", "B"])
        XCTAssertEqual(Conversations.grouped([a, b, c, other]).mapValues { $0.map(\.id) }, ["A": ["A", "B", "C"], "D": ["D"]])
        // The list may not hold the one in the middle any more.
        XCTAssertEqual(Conversations.superseded([a, c]), ["A"])
    }

    func testARunningSessionIsNeverHidden() {
        XCTAssertEqual(Conversations.superseded([member("A", at: 100, live: true), member("B", from: [("A", "fork")], at: 200, made: 101)]), [])
    }

    /// The user went on in the old one after the copy was made: two conversations now.
    func testAParentThatWentOnByItselfStays() {
        XCTAssertEqual(Conversations.superseded([member("A", at: 150), member("B", from: [("A", "fork")], at: 200, made: 101)]), [])
    }

    func testABranchTheUserMadeLeavesBoth() {
        let a = member("A", at: 100)
        let b = member("B", from: [("A", "branch")], at: 200, made: 101)
        XCTAssertEqual(Conversations.superseded([a, b]), [])
        // The branch was moved to another account then: the branch goes, the trunk stays.
        XCTAssertEqual(Conversations.superseded([a, b, member("C", from: [("A", "branch"), ("B", "fork")], at: 300, made: 201)]), ["B"])
    }
}
