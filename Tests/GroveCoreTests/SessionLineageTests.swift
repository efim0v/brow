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

    func testACopyNamesTheSessionsItWasMadeFrom() throws {
        let path = try transcript("C", [filler, derived("C", from: [("A", "fork"), ("B", "fork")]), filler])
        let lineage = try XCTUnwrap(SessionLineage.read(transcript: path))
        XCTAssertEqual(lineage.ancestors.map(\.id), ["A", "B"])
        XCTAssertEqual(SessionLineage.read(transcript: try transcript("A", [filler]))?.ancestors, [])
        XCTAssertNil(SessionLineage.read(transcript: "/nowhere/A.jsonl"))
    }

    /// The record stands at the top of a copy; a long one has megabytes after it.
    func testTheRecordIsFoundAtTheTopOfALongTranscript() throws {
        let path = try transcript("B", [derived("B", from: [("A", "fork")])] + Array(repeating: filler, count: 3000))
        XCTAssertEqual(SessionLineage.read(transcript: path)?.ancestors.map(\.id), ["A"])
    }

    func testCompactNamesTheSessionItselfWhichIsNoAncestor() throws {
        let path = try transcript("B", [derived("B", from: [("A", "fork"), ("B", "compact")])])
        XCTAssertEqual(SessionLineage.read(transcript: path)?.ancestors, [.init(id: "A", via: "fork")])
    }

    func testAnEntryThatOnlyQuotesTheRecordIsNotOne() throws {
        let quote = #"{"type":"user","message":{"content":"{\"type\":\"derived-from\"}"},"toolUseResult":{"type":"derived-from","sessions":[{"id":"X"}]}}"#
        XCTAssertEqual(SessionLineage.read(transcript: try transcript("B", [quote]))?.ancestors, [])
    }

    func testACopyWithoutARecordStillSaysWhereItsEntriesCameFrom() throws {
        let path = try transcript("B", [#"{"type":"user","forkedFrom":{"sessionId":"A","messageUuid":"m"}}"#])
        XCTAssertEqual(SessionLineage.read(transcript: path)?.ancestors.map(\.id), ["A"])
    }

    /// Its entries name the session it was copied from last, the record all of them.
    func testTheRecordWinsOverWhatTheEntriesSay() throws {
        let copied = #"{"type":"user","forkedFrom":{"sessionId":"B","messageUuid":"m"},"text":"\#(String(repeating: "x", count: 900))"}"#
        let path = try transcript("C", [derived("C", from: [("A", "fork"), ("B", "fork")])] + Array(repeating: copied, count: 300))
        XCTAssertEqual(SessionLineage.read(transcript: path)?.ancestors.map(\.id), ["A", "B"])
    }
}
